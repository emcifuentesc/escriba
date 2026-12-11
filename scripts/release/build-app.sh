#!/bin/bash
# Builds Escriba.app for release and signs it with hardened runtime, inside out. Needs Xcode 27 (README, Build).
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
    -derivedDataPath "$work/DerivedData" SYMROOT="$work/Products" \
    MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
    CODE_SIGN_IDENTITY=- build >&2

app=$work/Products/Release/Escriba.app

swift "$root/scripts/release/check-kernels.swift" "$app" >&2

sign() { codesign --force --timestamp --options runtime --sign "$identity" "$@" >&2; }

sparkle=$app/Contents/Frameworks/Sparkle.framework/Versions/B
sign "$sparkle/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$sparkle/XPCServices/Downloader.xpc"
sign "$sparkle/Autoupdate"
sign "$sparkle/Updater.app"
for nested in "$app"/Contents/Frameworks/*.framework "$app"/Contents/Frameworks/*.dylib "$app"/Contents/Resources/*.bundle; do
    [ -e "$nested" ] && sign "$nested"
done
sign --entitlements "$root/App/Escriba.entitlements" "$app"

codesign --verify --deep --strict --verbose=2 "$app" >&2
echo "$app"
