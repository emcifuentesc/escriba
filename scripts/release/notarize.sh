#!/bin/bash
# Submits a file to Apple's notary service and waits. On rejection prints the notary log and fails.
# Usage: notarize.sh <file>
# Needs NOTARY_KEY_ID, NOTARY_ISSUER_ID and the App Store Connect API key at $RUNNER_TEMP/notary-key.p8.
set -euo pipefail

file=$1
key=(--key "$RUNNER_TEMP/notary-key.p8" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")

result=$(xcrun notarytool submit "$file" "${key[@]}" --wait --timeout 30m --output-format json) || true
echo "$result"
id=$(plutil -extract id raw - <<<"$result")
status=$(plutil -extract status raw - <<<"$result" || echo unknown)
if [ "$status" != Accepted ]; then
    xcrun notarytool log "$id" "${key[@]}"
    exit 1
fi
