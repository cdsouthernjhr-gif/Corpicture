#!/usr/bin/env bash
# Checks what the finished APK may do: only the known permissions, no backup, no unprotected connections.
set -euo pipefail
cd "$(dirname "$0")/.."
folder=apps/android/build/app/outputs/flutter-apk
apk=$folder/app-arm64-v8a-release.apk
aapt=$(ls "$ANDROID_HOME"/build-tools/*/aapt2 | sort -V | tail -1)
info=$("$aapt" dump badging "$apk")
echo "$info" | grep -E "^package|minSdk|sdkVersion|uses-permission|native-code" || true
wanted="FOREGROUND_SERVICE FOREGROUND_SERVICE_DATA_SYNC FOREGROUND_SERVICE_MEDIA_PROCESSING INTERNET POST_NOTIFICATIONS WAKE_LOCK"
found=$(echo "$info" | grep -oP "uses-permission: name='android\.permission\.\K[A-Z_]+" | sort -u | xargs)
[ "$found" = "$wanted" ] || { echo "The permissions are different: $found"; exit 1; }
manifest=$("$aapt" dump xmltree --file AndroidManifest.xml "$apk")
grep -q 'allowBackup.*=false' <<<"$manifest" || { echo "Backup is on."; exit 1; }
grep -q 'usesCleartextTraffic.*=false' <<<"$manifest" || { echo "Unprotected connections are allowed."; exit 1; }
unzip -l "$apk" | grep -E "\.onnx|libonnxruntime|libapp" || true
ls -l "$folder"/*.apk
