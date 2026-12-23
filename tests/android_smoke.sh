#!/usr/bin/env bash
# On a running emulator: the integration test, then the release APK as a user would open it.
set -euo pipefail
cd "$(dirname "$0")/../apps/android"
# Work must run in a foreground service, or Android would stop it when the user leaves the app.
seen=$(mktemp)
(while sleep 3; do adb shell dumpsys activity services app.restoreai.studio 2>/dev/null | grep -m1 'isForeground=true' >>"$seen" || true; done) &
watcher=$!
trap 'kill "$watcher" 2>/dev/null || true' EXIT # otherwise a failed test would never end
flutter test integration_test/app_test.dart -d emulator-5554 --dart-define="BRIDGE=${RESTOREAI_BRIDGE:-}" --dart-define="CLOUD=${RESTOREAI_CLOUD:-}"
kill "$watcher"
trap - EXIT
[ -s "$seen" ] || { echo "The work did not run in a foreground service."; exit 1; }
echo "Foreground service: $(head -1 "$seen")"
adb uninstall app.restoreai.studio >/dev/null 2>&1 || true
adb install build/app/outputs/flutter-apk/app-x86_64-release.apk
adb logcat -c
adb shell am start -W -n app.restoreai.studio/.MainActivity
sleep 6
mkdir -p ../../reports
adb exec-out screencap -p > ../../reports/android-home.png
# Close and open again, turned to the side.
adb shell am force-stop app.restoreai.studio
adb shell settings put system accelerometer_rotation 0
adb shell settings put system user_rotation 1
adb shell am start -W -n app.restoreai.studio/.MainActivity
sleep 6
adb exec-out screencap -p > ../../reports/android-wide.png
adb shell pidof app.restoreai.studio
if adb logcat -d | grep -E "FATAL EXCEPTION|E/flutter"; then echo "The app reported an error."; exit 1; fi
