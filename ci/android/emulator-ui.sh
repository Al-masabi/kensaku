#!/usr/bin/env bash
# UI test (android.yml "emulator-ui" job). Not required: it drives the web page
# through uiautomator, which does not see all of it.
#   1. searching finds the PDF with an Arabic name and spaces by its name,
#   2. tapping it without a viewer installed says so,
#   3. tapping it with a viewer opens it there,
#   4. the health page names what the "issues" count stands for.
source "$(dirname "$0")/emulator-lib.sh"

APK_DIR="${GITHUB_WORKSPACE:-$PWD}/apk"
APK="$(find "$APK_DIR" -type f -name '*.apk' 2>/dev/null | head -1)"
[ -n "$APK" ] || fail "x86_64 APK artifact is missing under $APK_DIR (cwd=$PWD; files=$(find "$GITHUB_WORKSPACE" -maxdepth 5 -type f -name '*.apk' 2>/dev/null | tr '\n' ' '))"
adb root >/dev/null || fail "cannot restart adb as root"
sleep 2
adb wait-for-device
adb shell appops set "$PKG" MANAGE_EXTERNAL_STORAGE allow 2>/dev/null || true
adb install -r "$APK" || fail "the APK does not install: $APK"
adb shell pm clear "$PKG" >/dev/null
adb shell appops set "$PKG" MANAGE_EXTERNAL_STORAGE allow

STEP="start with an index"
put_data "$TMP/config.json" config.json || fail "cannot seed the config: $PUT_DATA_ERROR"
put_models
launch
wait_log 'boot: home shown' 60 || fail "blank screen: the web UI never became ready"
wait_text '^[1-9][0-9]* files?$' 60 || fail "nothing was indexed"
sleep 5

STEP="search"
# A text field with suggestions is reported as AutoCompleteTextView.
tap_text 'widget\.(EditText|AutoCompleteTextView)' || fail "no search field on screen: $(nodes | head -c 3000)"
sleep 1
adb shell input text resume
# The home screen lists the file under Recent, so its name alone proves nothing:
# only a live search shows a result count.
wait_text '^1 result$' 30 || fail "typing did not find exactly the one matching file"

# uiautomator does not list the result card although it is on screen. Compare the
# page, the engine's accessibility tree and what Android reports for it.
mark
snap "search results"
python3 -c 'import websocket' 2>/dev/null || pip install -q --break-system-packages websocket-client >/dev/null 2>&1
CARD="$(python3 "$HERE/card-evidence.py" "$(adb shell pidof $PKG)" 2>&1 | tail -n 12)"
ANDROID="$(since -s AccessibilityNodeInfoDumper | grep -E 'Skipping|Null child' | cut -c1-700)"
printf '%s\n--- uiautomator\n%s\n' "$CARD" "$ANDROID" > "$OUT/card-evidence.txt"
report notice "Result card" "$CARD
--- uiautomator lists the card: $(nodes | grep -c 'نسخة') node(s); children it left out:
$(printf '%s' "$ANDROID" | head -n 4)"

# Tap where the only card is, right under the toolbar; which file it was is
# proven by the app that receives it.
tap_result() {
  local bottom
  bottom="$(nodes | sed -nE 's/^.*\[[0-9]+,[0-9]+\]\[[0-9]+,([0-9]+)\] Sort results$/\1/p' | tail -n 1)"
  [ -n "$bottom" ] || return 1
  adb shell input tap 160 $((bottom + 60))
}

STEP="tap without a viewer"
disable_pdf_viewers
mark
tap_result || fail "cannot find the result to tap"
wait_log 'KensakuOpen.*error=no-app' 15 || fail "expected no-app, got: $(since -s KensakuOpen | tail -n 3)"
wait_text 'No app on this device can open this file' 10 || fail "no message shown to the user"
snap "no viewer message"
GONE=""
for _ in $(seq 10); do
  sleep 1
  screen_text | grep -q 'No app on this device' || { GONE=1; break; }
done
[ -n "$GONE" ] || fail "the message does not go away"

STEP="tap with a viewer"
bash "$HERE/test-viewer/build.sh" "$TMP/viewer.apk" || fail "test viewer does not build"
adb install -r "$TMP/viewer.apk" || fail "test viewer does not install"
mark
tap_result || fail "cannot find the result to tap"
wait_log "$FIXTURE_READ" 20 ||
  fail "the viewer did not get the file: $(since -s KensakuViewer KensakuOpen | tail -n 4)"
snap "tap opened PDF"
OPENED="$(since -s KensakuViewer | tail -n 1)"

report notice "Tapping a result opens it" "$OPENED"

# Informational: which health checks warn, on a finished install and on one
# whose model downloads all failed.
health() {
  adb shell am force-stop $PKG
  sleep 1
  launch >/dev/null
  wait_log 'boot: home shown' 30
  sleep 5
  tap_text '[0-9]+ (health )?issue' || { report notice "Health: $1" "no issues shown"; return; }
  sleep 3
  report notice "Startup times on the Health page: $1" "$(nodes | sed -E 's/^[A-Za-z]+ \[[^ ]+ ?//' | grep . | sed -n '/^Startup time/,/^Copy diagnostics/p' | tr '\n' ' ')"
  tap_text '^Run checks' && sleep 8
  snap "health $1"
  report notice "Health: $1" "$(nodes | sed -E 's/^[A-Za-z]+ \[[^ ]+ ?//' | grep . | sed -n '/^Run checks/,/^ok$/p' | head -n 40)"
}
health "models present, OCR off"
sed 's/"ocr_enabled": false/"ocr_enabled": true/' "$TMP/config.json" > "$TMP/config-ocr.json"
adb shell am force-stop $PKG
put_data "$TMP/config-ocr.json" config.json
adb shell rm -rf $CFGDIR/models
health "no models, OCR on"
