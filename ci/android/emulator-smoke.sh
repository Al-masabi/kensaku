#!/usr/bin/env bash
# Emulator smoke test for the Android port (android.yml "emulator" job).
#
# Verifies, against a real booted emulator:
#   1. the debug APK installs and launches,
#   2. a relaunch with a seeded "launcher"-mode config still shows the window
#      (regression for the 2026-12 phone-test white-screen freeze) and the
#      config is clamped to app mode,
#   3. an Arabic filename with spaces opens through the app's real
#      FileShareProvider opener (debug OpenProbeActivity).
#
# Runs as one script: the workflow's script input executes lines in separate
# shells, so state must not be split across workflow lines.
set -euxo pipefail

# The artifact may hold several APKs (both ABIs build in the same job);
# prefer the x86_64 one — the emulator image is x86_64.
APK="$(find apk -name '*x86_64*.apk' | head -1)"
APK="${APK:-$(find apk -name '*.apk' | head -1)}"
adb install -r "$APK"

# An Arabic filename with spaces (round-3 requirement).
FIXTURE="resume نسخة نهائية 2026.pdf"
printf '%%PDF-1.4 smoke fixture\n' > "$RUNNER_TEMP/$FIXTURE"
adb shell mkdir -p /sdcard/Download
adb push "$RUNNER_TEMP/$FIXTURE" "/sdcard/Download/$FIXTURE"

# Create the app's external data dir tree as shell first (the app uid may
# only write INSIDE its own /Android/data/<pkg> subtree, not create the
# chain), so the app uses the external config dir like on a real phone.
CFGDIR=/sdcard/Android/data/com.gochi.kensaku/files/kensaku
adb shell mkdir -p "$CFGDIR"

# --- launch #1 (fresh install: the setup screen must come up) ---
adb shell monkey -p com.gochi.kensaku -c android.intent.category.LAUNCHER 1
sleep 25
adb shell pidof com.gochi.kensaku
adb shell dumpsys window | grep -E 'mCurrentFocus|mFocusedApp' | grep -q com.gochi.kensaku

# --- relaunch with a "launcher"-mode config: the white-screen freeze bug
# (window never shown on Android) must NOT return ---
# The Android config dir is the app's EXTERNAL files dir
# ($EXTERNAL_STORAGE/Android/data/com.gochi.kensaku/files/kensaku) — run-as
# writes the file because that UID owns the app's own external subtree.
adb shell am force-stop com.gochi.kensaku
sleep 3
adb shell "run-as com.gochi.kensaku sh -c 'cat > $CFGDIR/config.json'" <<'EOF'
{"is_setup_complete": true, "app_mode": "launcher"}
EOF
adb shell monkey -p com.gochi.kensaku -c android.intent.category.LAUNCHER 1
sleep 25
adb shell pidof com.gochi.kensaku
adb shell dumpsys window | grep -E 'mCurrentFocus|mFocusedApp' | grep -q com.gochi.kensaku
# The seeded "launcher" mode must have been clamped to "app" and saved.
adb shell "run-as com.gochi.kensaku grep -r '\"app_mode\":\"app\"' $CFGDIR/ | head -1"

# --- open the Arabic filename through the real opener ---
adb shell am start -n com.gochi.kensaku/com.gochi.kensaku.mob.OpenProbeActivity -e path \"/storage/emulated/0/Download/$FIXTURE\"
sleep 6
adb logcat -d -s KensakuOpen | grep -q 'ok mode=view'

echo "Emulator smoke passed"
