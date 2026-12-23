#!/usr/bin/env bash
# Checks what the finished APK may do. The app must not be able to use the internet or be backed up.
set -euo pipefail
cd "$(dirname "$0")/.."
apk=apps/android/build/app/outputs/flutter-apk/app-release.apk
aapt=$(ls "$ANDROID_HOME"/build-tools/*/aapt2 | sort -V | tail -1)
info=$("$aapt" dump badging "$apk")
echo "$info" | grep -E "^package|minSdk|sdkVersion|uses-permission|native-code" || true
if echo "$info" | grep -q "android.permission.INTERNET"; then echo "The app asks for internet access."; exit 1; fi
"$aapt" dump xmltree --file AndroidManifest.xml "$apk" | grep -q 'allowBackup.*=false' || { echo "Backup is on."; exit 1; }
