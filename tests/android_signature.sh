#!/usr/bin/env bash
# Checks that every finished file is signed with the key in key.properties, and not with a test key.
set -euo pipefail
cd "$(dirname "$0")/.."
props=apps/android/android/key.properties
value() { sed -n "s/^$1=//p" $props; }
key=$(KEYPASS=$(value storePassword) keytool -list -v -keystore "$(value storeFile)" -storepass:env KEYPASS -alias restoreai | sed -n 's/.*SHA256: //p' | tr -d ': \r' | tr A-F a-f)
[ ${#key} = 64 ]
signer=$(ls "$ANDROID_HOME"/build-tools/*/apksigner | sort -V | tail -1)
for f in dist/android/*.apk; do
  "$signer" verify --print-certs "$f" | grep -q "SHA-256 digest: $key" || { echo "$f has another signature."; exit 1; }
done
for f in dist/android/*.aab; do
  keytool -printcert -jarfile "$f" | tr -d ': ' | tr A-F a-f | grep -q "$key" || { echo "$f has another signature."; exit 1; }
done
echo "$(ls dist/android | wc -l) files have the right signature."
