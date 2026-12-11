#!/bin/bash
# Prints the Homebrew cask for a release, for Casks/escriba.rb in emcifuentesc/homebrew-escriba.
# Usage: cask.sh <version> <dmg-sha256>
set -euo pipefail

version=$1
sha256=$2

cat <<EOF
cask "escriba" do
  version "$version"
  sha256 "$sha256"

  url "https://github.com/emcifuentesc/escriba/releases/download/v#{version}/Escriba-#{version}.dmg"
  name "Escriba"
  desc "On-device speech-to-text for meetings, recordings and dictation"
  homepage "https://github.com/emcifuentesc/escriba"

  livecheck do
    url "https://github.com/emcifuentesc/escriba/releases/latest/download/appcast.xml"
    strategy :sparkle, &:short_version
  end

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: ">= :tahoe"

  app "Escriba.app"

  uninstall quit: "com.emcifuentesc.Escriba"

  zap trash: [
    "~/Library/Application Support/Escriba",
    "~/Library/Caches/com.emcifuentesc.Escriba",
    "~/Library/HTTPStorages/com.emcifuentesc.Escriba",
    "~/Library/Preferences/com.emcifuentesc.Escriba.plist",
    "~/Library/Saved Application State/com.emcifuentesc.Escriba.savedState",
  ]
end
EOF
