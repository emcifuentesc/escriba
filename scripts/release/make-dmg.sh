#!/bin/bash
# Makes Escriba's .dmg: the app and an Applications link, laid out with large icons on a notebook-paper background.
# Usage: make-dmg.sh <Escriba.app> <output.dmg>
# Needs python3; installs dmgbuild into a throwaway virtualenv.
set -euo pipefail

app=$1
dmg=$2
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

swift "$here/dmg-background.swift" "$work"
tiffutil -cathidpicheck "$work/background.png" "$work/background@2x.png" -out "$work/background.tiff" >/dev/null

python3 -m venv "$work/venv"
"$work/venv/bin/pip" install --quiet --disable-pip-version-check "dmgbuild==2.0.0"

rm -f "$dmg"
"$work/venv/bin/dmgbuild" -s "$here/dmg-settings.py" -D app="$app" -D background="$work/background.tiff" \
  Escriba "$dmg"
