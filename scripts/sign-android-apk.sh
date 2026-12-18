#!/usr/bin/env bash
# Usage: sign-android-apk.sh <unsigned-or-dev-signed.apk> <output.apk>
# Env: ANDROID_KEYSTORE_BASE64, ANDROID_KEYSTORE_PASSWORD, ANDROID_KEY_ALIAS,
#      ANDROID_KEY_PASSWORD (optional), ANDROID_CERT_SHA256 (expected signer digest)
set -euo pipefail

input=$1
output=$2
: "${ANDROID_KEYSTORE_BASE64:?}" "${ANDROID_KEYSTORE_PASSWORD:?}" "${ANDROID_KEY_ALIAS:?}" "${ANDROID_CERT_SHA256:?}"
export ANDROID_KEY_PASSWORD=${ANDROID_KEY_PASSWORD:-$ANDROID_KEYSTORE_PASSWORD}

signer=$(find "$ANDROID_HOME/build-tools" -name apksigner | sort -V | tail -1)
keystore=$(mktemp "${RUNNER_TEMP:-/tmp}/keystore.XXXXXX")
trap 'rm -f "$keystore"' EXIT
base64 -d <<<"$ANDROID_KEYSTORE_BASE64" >"$keystore"

"$signer" sign --ks "$keystore" --ks-pass env:ANDROID_KEYSTORE_PASSWORD \
  --ks-key-alias "$ANDROID_KEY_ALIAS" --key-pass env:ANDROID_KEY_PASSWORD \
  --v4-signing-enabled false --out "$output" "$input"
"$signer" verify --verbose "$output"

certs=$("$signer" verify --print-certs "$output")
actual=$(sed -nE 's/^Signer[^:]* certificate SHA-256 digest: ([0-9a-fA-F]+)\s*$/\1/p' <<<"$certs" | tr a-f A-F | sort -u)
expected=$(tr -d ': ' <<<"$ANDROID_CERT_SHA256" | tr a-f A-F)
if [[ "$actual" != "$expected" ]]; then
  echo "$certs" >&2
  echo "::error::APK signer certificate ${actual:-<none>} does not match $expected" >&2
  rm -f "$output"
  exit 1
fi
