#!/usr/bin/env bash
# Checks that every finished file is signed with the key in key.properties, and not with a test key.
set -euo pipefail
cd "$(dirname "$0")/.."
props=apps/android/android/key.properties
value() { sed -n "s/^$1=//p" $props; }
key=$(KEYPASS=$(value storePassword) keytool -list -v -keystore "$(value storeFile)" -storepass:env KEYPASS -alias restoreai | sed -n 's/.*SHA256: //p' | tr -d ': \r' | tr A-F a-f)
[ ${#key} = 64 ]
signer=$(ls "$ANDROID_HOME"/build-tools/*/apksigner | sort -V | tail -1)
for f in dist/android/*; do
  # Read everything first: a closed pipe would look like a failure.
  if [[ $f == *.apk ]]; then said=$("$signer" verify --print-certs "$f"); else said=$(keytool -printcert -jarfile "$f"); fi
  plain=$(tr -d ': ' <<<"$said" | tr A-F a-f)
  [[ $plain == *"$key"* ]] || { echo "$f has another signature: $said"; exit 1; }
done
echo "$(ls dist/android | wc -l) files have the right signature."
