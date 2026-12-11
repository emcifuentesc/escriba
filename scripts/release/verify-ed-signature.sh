#!/bin/bash
# Checks a sign_update EdDSA signature against the SUPublicEDKey in project.yml, so a release can't ship an update
# that installed apps would reject.
# Usage: verify-ed-signature.sh <file> <base64-signature>
set -euo pipefail

file=$1
signature=$2
root=$(cd "$(dirname "$0")/../.." && pwd)
openssl=$(brew --prefix openssl@3)/bin/openssl
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

public_key=$(sed -n 's/^ *SUPublicEDKey: *//p' "$root/project.yml")
# An Ed25519 SubjectPublicKeyInfo is this fixed DER prefix followed by the 32-byte raw key.
{ printf '\x30\x2a\x30\x05\x06\x03\x2b\x65\x70\x03\x21\x00'; base64 -d <<<"$public_key"; } >"$tmp/public.der"
base64 -d <<<"$signature" >"$tmp/signature"
"$openssl" pkeyutl -verify -pubin -keyform DER -inkey "$tmp/public.der" -rawin -in "$file" -sigfile "$tmp/signature"
