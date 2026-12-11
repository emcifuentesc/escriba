#!/bin/bash
# Builds Escriba.app for release and signs it with hardened runtime, inside out.
# Usage: build-app.sh <version> <build-number> <signing-identity> <work-dir>
# Prints the path of the signed app.
set -euo pipefail

version=$1
build=$2
identity=$3
work=$4
root=$(cd "$(dirname "$0")/../.." && pwd)

cd "$root"
xcodegen >&2
xcodebuild -scheme Escriba -configuration Release -destination 'generic/platform=macOS' \
    -derivedDataPath "$work/DerivedData" \
    MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" \
    MACOSX_DEPLOYMENT_TARGET=26.0 ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
    CODE_SIGN_IDENTITY=- build >&2

app=$work/DerivedData/Build/Products/Release/Escriba.app

# Xcode 26 compiles cohere-metal's kernels into a metallib instead of copying them, but the engine compiles the
# .metal sources at runtime (README, Build). Putting them back makes a runner build behave like an Xcode 27 one.
kernels=$work/DerivedData/SourcePackages/checkouts/cohere-metal/Sources/CohereMetal
bundle=$app/Contents/Resources/cohere-metal_CohereMetal.bundle
[ -d "$bundle" ] || { echo "error: $bundle is missing" >&2; exit 1; }
cp "$kernels"/*.metal "$bundle/"

sign() { codesign --force --timestamp --options runtime --sign "$identity" "$@" >&2; }

sparkle=$app/Contents/Frameworks/Sparkle.framework/Versions/B
sign "$sparkle/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$sparkle/XPCServices/Downloader.xpc"
sign "$sparkle/Autoupdate"
sign "$sparkle/Updater.app"
for framework in "$app"/Contents/Frameworks/*.framework "$app"/Contents/Frameworks/*.dylib; do
    [ -e "$framework" ] && sign "$framework"
done
sign --entitlements "$root/App/Escriba.entitlements" "$app"

codesign --verify --deep --strict --verbose=2 "$app" >&2
echo "$app"
