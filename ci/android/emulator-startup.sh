#!/usr/bin/env bash
# Startup of this release build next to an earlier one (android.yml
# "emulator-startup" job). Both run on the same emulator with the same index and
# take turns, because two runs of the workflow differ more than two builds do.
source "$(dirname "$0")/emulator-lib.sh"

STEP="set up"
NEW="$(find "$PWD/release-apk" -name '*.apk' | head -1)"
OLD="$(find "$PWD/baseline-apk" -name '*.apk' | head -1)"
[ -n "$NEW" ] && [ -n "$OLD" ] || fail "an APK is missing: new=[$NEW] old=[$OLD]"
adb root >/dev/null || fail "cannot restart adb as root"
sleep 2
adb wait-for-device
# Seeding the config needs run-as, which only the debug build allows.
adb install -r "$(find "$PWD/apk" -name '*.apk' | head -1)" || fail "the debug APK does not install"
adb shell appops set "$PKG" MANAGE_EXTERNAL_STORAGE allow
for f in src-tauri/tests/fixtures/documents/*.*; do
  adb push "$f" /sdcard/Download/ >/dev/null || fail "cannot push $f"
done
put_data "$TMP/config.json" config.json || fail "cannot seed the config: $PUT_DATA_ERROR"

STEP="compare"
for round in 1 2 3 4; do
  for build in OLD NEW; do
    adb install -r "${!build}" >/dev/null || fail "$build does not install"
    # The first start after an install also prepares the code.
    WHY="$(cold_starts 1 /dev/null)" || fail "$build: $WHY"
    WHY="$(cold_starts 6 "$TMP/$build.txt")" || fail "$build: $WHY"
  done
done
report notice "Release startup before and after, median of 24 cold starts (ms)" \
  "$(startup_table "$TMP/NEW.txt" "$TMP/OLD.txt")"
cp "$TMP/OLD.txt" "$TMP/NEW.txt" "$OUT/"
