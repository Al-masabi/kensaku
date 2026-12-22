#!/usr/bin/env bash
# Emulator smoke test for the Android port (android.yml "emulator" job).
#
# Against a real booted emulator it checks:
#   1. first launch on a fresh install shows the setup screen,
#   2. updating from a build that kept its data on shared storage keeps the
#      settings and indexes the same folders,
#   3. relaunch with a saved "launcher" config shows the home screen and the
#      config is rewritten to "app" (the 2026-12 white-screen freeze),
#   4. Back, then launching again into the still-running process, shows the UI,
#   5. searching and tapping a PDF with an Arabic name and spaces hands it to
#      another app that can read it; without a viewer the app says so,
#   6. "show in folder" opens the system Files app,
#   7. the app stays open when Google Play services restart.
#
# "The process is alive" is not proof: the freeze kept a live process with an
# empty window. Every launch check therefore reads text out of the web page.
#
# Results go to GitHub annotations as well as the log, so they can be read
# through the API. Runs as one script: the workflow's script input executes
# lines in separate shells.
set -uo pipefail

PKG=com.gochi.kensaku
ACTIVITY=$PKG/.MainActivity
CFGDIR=/data/data/$PKG/files/kensaku
FIXTURE="resume نسخة نهائية 2026.pdf"
TMP="${RUNNER_TEMP:-/tmp}"
STEP="setup"

escape() { sed -e 's/%/%25/g' | sed -e ':a;N;$!ba;s/\r//g;s/\n/%0A/g'; }
# GitHub cuts an annotation at 4096 bytes, line breaks included.
report() { echo "::$1 title=$2::$(printf '%s' "$3" | head -c 3900 | escape)"; }

fail() {
  echo "FAILED at [$STEP]: $1"
  local log
  log="$(adb logcat -d -v time 2>/dev/null |
    grep -E 'KensakuBoot|KensakuOpen|KensakuViewer|RustStdoutStderr|Tauri|AndroidRuntime|FATAL|chromium|ActivityTaskManager: (START|Displayed)' |
    grep -vE 's_glBind|D.AndroidRuntime|I.AndroidRuntime|nativeloader' | tail -n 25 | cut -c1-200)"
  report error "Smoke failed: $STEP" "$1
--- focus
$(adb shell dumpsys window | grep -E 'mCurrentFocus|mFocusedApp')
--- screen
$(nodes | grep -vE '^(View|FrameLayout|LinearLayout) [^ ]+ $' | head -c 2500)
--- logcat
$log"
  report error "Why the process ended" "$(adb shell dumpsys activity exit-info $PKG |
    grep -E 'timestamp=|reason=|description=' | head -n 12)
--- events
$(adb logcat -d -b events | grep -E 'am_(crash|kill|proc_died|proc_start|anr)|wm_(destroy|finish)' | grep $PKG | tail -n 12 | cut -c1-220)
--- crash buffer
$(adb logcat -d -b crash | tail -n 45 | cut -c1-180)
--- crash.log
$(adb shell "tail -n 15 $CFGDIR/crash.log; tail -n 6 $CFGDIR/kensaku.log" 2>&1)"
  screenshot
  exit 1
}

# The screen as an 8-colour PNG, base64 in warning annotations: artifacts and
# logs cannot be read through the API, annotations can.
screenshot() {
  adb exec-out screencap -p > "$TMP/screen.png" || return 0
  python3 -c 'import PIL' 2>/dev/null || pip install -q --break-system-packages pillow >/dev/null 2>&1
  python3 - "$TMP/screen.png" <<'PY' || return 0
import base64, io, sys
from PIL import Image
out = io.BytesIO()
Image.open(sys.argv[1]).convert("RGB").quantize(8).save(out, "PNG", optimize=True)
data = base64.b64encode(out.getvalue()).decode()
for n, i in enumerate(range(0, min(len(data), 32000), 4000)):
    print(f"::warning title=screen.png.b64 {n}::{data[i:i + 4000]}")
PY
}

# All text the accessibility tree exposes, which includes the web page.
dump_ui() {
  adb shell rm -f /sdcard/ui.xml >/dev/null 2>&1
  adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1
  adb shell cat /sdcard/ui.xml 2>/dev/null
}
screen_text() {
  dump_ui | grep -oE '(text|content-desc)="[^"]+"' | sed -E 's/^[a-z-]+="(.*)"$/\1/' | sort -u
}

# wait_text <extended regex> <seconds>
wait_text() {
  local deadline=$((SECONDS + $2))
  while [ $SECONDS -lt $deadline ]; do
    if screen_text | grep -qE "$1"; then return 0; fi
    sleep 1
  done
  return 1
}

# wait_log <extended regex> <seconds>
wait_log() {
  local deadline=$((SECONDS + $2))
  while [ $SECONDS -lt $deadline ]; do
    if adb logcat -d | grep -qE "$1"; then return 0; fi
    sleep 1
  done
  return 1
}

# tap_text <regex>: taps the first node whose text, description or class matches.
# A WebView only builds its accessibility tree once something has asked for it,
# so the first dump after a launch can be empty: look a few times.
tap_text() {
  local _
  for _ in 1 2 3 4 5; do
    tap_once "$1" && return 0
    sleep 1
  done
  return 1
}
tap_once() {
  local xy
  xy="$(dump_ui | python3 -c '
import re, sys
import xml.etree.ElementTree as ET
raw = sys.stdin.read()
for node in ET.fromstring(raw[raw.index("<?xml"):]).iter("node"):
    label = " ".join(node.get(k, "") for k in ("text", "content-desc", "class"))
    if re.search(sys.argv[1], label):
        a, b, c, d = map(int, re.findall(r"-?\d+", node.get("bounds")))
        if c > a and d > b:
            print((a + c) // 2, (b + d) // 2)
            break
' "$1")"
  [ -n "$xy" ] || return 1
  # shellcheck disable=SC2086
  adb shell input tap $xy
}

# put_data <local file> <path under the data dir>: written as the app's own
# user, so ownership and SELinux labels match what the app creates itself.
put_data() {
  adb push "$1" /data/local/tmp/put >/dev/null &&
    adb shell "cat /data/local/tmp/put | run-as $PKG sh -c 'mkdir -p files/kensaku/models && cat > files/kensaku/$2'"
}

# One line per node: short class, bounds, text or description.
nodes() {
  dump_ui | python3 -c '
import sys
import xml.etree.ElementTree as ET
raw = sys.stdin.read()
for n in ET.fromstring(raw[raw.index("<?xml"):]).iter("node"):
    print(n.get("class", "").split(".")[-1], n.get("bounds"), n.get("text") or n.get("content-desc") or "")
'
}

launch() {
  adb logcat -c
  adb shell am start -W -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n $ACTIVITY
}

# Milestones of the last launch, in ms since Android started the activity.
timings() {
  adb logcat -d -v epoch | python3 -c '
import re, sys
start = None
for line in sys.stdin:
    m = re.match(r"\s*(\d+\.\d+)", line)
    if not m:
        continue
    at = float(m.group(1))
    if start is None and "START u0" in line and "com.gochi.kensaku/" in line:
        start = at
    hit = re.search(r"(KensakuBoot\s*: .*|\[Kensaku\] (?:boot|Failed).*|\[boot\] .*|Displayed com\.gochi\.kensaku.*)", line)
    if start is not None and hit:
        print(f"{(at - start) * 1000:7.0f} ms  {hit.group(1).strip()[:110]}")
'
}

# --- setup -----------------------------------------------------------------
adb root >/dev/null
sleep 2
adb wait-for-device
adb logcat -G 8M

APK="$(find apk -name '*x86_64*.apk' | head -1)"
APK="${APK:-$(find apk -name '*.apk' | head -1)}"
adb install -r "$APK" || fail "the APK does not install"
report notice "Device" "Android $(adb shell getprop ro.build.version.release), $(adb shell dumpsys webviewupdate | grep -m1 'Current WebView package')"

printf '%%PDF-1.4 smoke fixture\n' > "$TMP/$FIXTURE"
printf 'quarterly notes about invoices and travel\n' > "$TMP/notes.txt"
adb shell mkdir -p /sdcard/Download
adb push "$TMP/$FIXTURE" "/sdcard/Download/$FIXTURE" || fail "cannot push the fixture"
adb push "$TMP/notes.txt" /sdcard/Download/notes.txt
adb shell appops set $PKG MANAGE_EXTERNAL_STORAGE allow

# --- 1. fresh install ------------------------------------------------------
STEP="first launch"
launch
wait_log '\[boot\] UI ready' 60 || fail "the web UI never became ready"
wait_text 'Kensaku|Continue|Next|Welcome' 20 || fail "no setup text on screen"
FIRST="$(timings)"
report notice "Boot: fresh install" "$FIRST"
adb shell ls $CFGDIR/kensaku.log >/dev/null || fail "the app does not keep its data in $CFGDIR:
$(adb shell "find /data/data/$PKG /data/media/0/Android/data -name kensaku.log 2>/dev/null")"

# --- 2. update from a build that kept its data on shared storage ------------
STEP="update from an older build"
# Every field without a serde default is required: a config that misses one
# counts as corrupt and is replaced by defaults, which would pass this step
# without testing anything. The watched folder is checked below to catch that.
cat > "$TMP/config.json" <<'JSON'
{"is_setup_complete": true, "first_scan_done": true, "app_mode": "launcher",
 "auto_update": true, "auto_install_updates": true, "ocr_enabled": false, "theme": "dark",
 "watched_dirs": ["/storage/emulated/0/Download"], "excluded_dirs": [".git"],
 "excluded_extensions": [], "shortcut": "Alt+Space", "max_results": 50}
JSON
adb shell am force-stop $PKG
adb shell pm clear $PKG
adb shell appops set $PKG MANAGE_EXTERNAL_STORAGE allow
OLD=/data/media/0/Android/data/$PKG
adb shell mkdir -p $OLD/files/kensaku
adb push "$TMP/config.json" $OLD/files/kensaku/config.json || fail "cannot seed the old data"
adb shell chown -R "$(adb shell stat -c %u /data/data/$PKG | tr -d '\r')" $OLD
adb shell chmod -R a+rwX $OLD
launch
wait_log '\[boot\] UI ready' 60 || fail "blank screen after the update"
wait_text '^[1-9][0-9]* files?$' 60 || fail "the old settings were lost or nothing was indexed:
$(adb shell "ls -la $CFGDIR $OLD/files/kensaku")"
report notice "Update" "$(adb shell "ls $CFGDIR $OLD/files/kensaku")"
adb shell pm clear $PKG
adb shell appops set $PKG MANAGE_EXTERNAL_STORAGE allow

# --- 3. relaunch with a saved launcher config ------------------------------
STEP="relaunch with a launcher config"
put_data "$TMP/config.json" config.json || fail "cannot seed the config"
# Part of a finished setup, and what a real launch has to load.
for f in model.safetensors tokenizer.json config.json; do
  curl -fsSL --retry 3 -o "$TMP/$f.model" "https://huggingface.co/minishlab/potion-base-8M/resolve/main/$f" &&
    put_data "$TMP/$f.model" "models/$f" ||
    echo "::warning::model file $f not available; launch timing excludes the model"
done
launch
wait_log '\[boot\] UI ready' 60 || fail "blank screen: the web UI never became ready"
adb shell cat $CFGDIR/config.json | tr -d ' \r\n' | grep -q '"app_mode":"app"' ||
  fail "launcher mode was not rewritten: $(adb shell cat $CFGDIR/config.json | head -c 600)"
adb shell cat $CFGDIR/config.json | tr -d ' \r\n' | grep -q '"auto_update":false' ||
  fail "auto-update was not switched off"
adb shell cat $CFGDIR/config.json | grep -q 'emulated/0/Download' ||
  fail "the seeded config was discarded: $(adb shell cat $CFGDIR/config.json | head -c 600)"
report notice "Boot: first scan" "$(timings)"
wait_text '^[1-9][0-9]* files?$' 60 || fail "nothing was indexed"
# Let the scan commit and embed, so the next cold launch has an index to load.
sleep 15

STEP="cold relaunch with an index"
adb shell am force-stop $PKG
sleep 2
launch
wait_log '\[boot\] UI ready' 60 || fail "blank screen: the web UI never became ready"
report notice "Boot: cold relaunch (index + model)" "$(timings)"

# --- 4. Back, then launch into the live process ----------------------------
STEP="back then relaunch"
PID="$(adb shell pidof $PKG)"
# `finish` is what Back does before Android 12 and what the system does to a
# background activity; `am` cannot finish one, so ask the test hook to.
adb shell am start -n $PKG/.mob.OpenProbeActivity -e mode finish-main >/dev/null
sleep 3
launch
wait_log '\[boot\] UI ready' 30 || fail "blank screen after relaunching into pid $PID"
[ "$(adb shell pidof $PKG)" = "$PID" ] || fail "the process restarted, so the case was not exercised"
report notice "Boot: relaunch into a live process" "$(timings)"

# --- 5. search and tap the PDF ---------------------------------------------
STEP="search"
sleep 3
# A text field with suggestions is reported as AutoCompleteTextView.
tap_text 'widget\.(EditText|AutoCompleteTextView)' || fail "no search field on screen: $(nodes | head -c 3000)"
sleep 1
adb shell input text resume
# The home screen lists the file under Recent, so its name alone proves nothing:
# only a live search shows a result count.
wait_text '^1 result$' 30 || fail "typing did not find exactly the one matching file"

# Some WebViews (113 on the API 34 image) do not expose the result cards to
# uiautomator, although they are on screen. Tap where the only card is, right
# under the toolbar; which file it was is proven by the app that receives it.
tap_result() {
  local bottom
  bottom="$(nodes | sed -nE 's/^.*\[[0-9]+,[0-9]+\]\[[0-9]+,([0-9]+)\] Sort results$/\1/p' | tail -n 1)"
  [ -n "$bottom" ] || return 1
  adb shell input tap 160 $((bottom + 60))
}

STEP="tap without a viewer"
for other in $(adb shell cmd package query-activities --brief -a android.intent.action.VIEW \
  -c android.intent.category.DEFAULT -d content://x/y -t application/pdf | grep / | cut -d/ -f1 | sort -u); do
  adb shell pm disable-user --user 0 "$other" >/dev/null
done
adb logcat -c
tap_result || fail "cannot find the result to tap"
wait_log 'KensakuOpen.*error=no-app' 15 || fail "expected no-app, got: $(adb logcat -d -s KensakuOpen | tail -n 3)"
wait_text 'No app on this device can open this file' 10 || fail "no message shown to the user"
GONE=""
for _ in $(seq 10); do
  sleep 1
  screen_text | grep -q 'No app on this device' || { GONE=1; break; }
done
[ -n "$GONE" ] || fail "the message does not go away"

STEP="tap with a viewer"
bash "$(dirname "$0")/test-viewer/build.sh" "$TMP/viewer.apk" || fail "test viewer does not build"
adb install -r "$TMP/viewer.apk" || fail "test viewer does not install"
adb logcat -c
tap_result || fail "cannot find the result to tap"
wait_log 'KensakuViewer.*read type=application/pdf head=%PDF-1.4 name=resume نسخة نهائية 2026.pdf' 20 ||
  fail "the viewer did not get the file: $(adb logcat -d -s KensakuViewer KensakuOpen | tail -n 4)"
OPENED="$(adb logcat -d -s KensakuViewer | tail -n 1)"

# --- 6. show in folder -----------------------------------------------------
STEP="show in folder"
adb shell "am start -n $PKG/.mob.OpenProbeActivity -e mode show -e path '/storage/emulated/0/Download/$FIXTURE'" >/dev/null
FOCUS=""
for _ in $(seq 15); do
  sleep 1
  FOCUS="$(adb shell dumpsys window | grep mCurrentFocus)"
  echo "$FOCUS" | grep -q documentsui && break
done
echo "$FOCUS" | grep -q documentsui || fail "the Files app did not open: $FOCUS"
wait_text 'notes.txt|resume' 15 || fail "the Files app does not show the folder"

# --- 7. Play services restart ----------------------------------------------
# Android kills the clients of a dying content provider, so an app that holds
# one from Play services disappears whenever those restart or update. WebView
# before 116 leaks such a hold in every app (chromium 498fed5c48), which is why
# this runs on an image with a newer one. Last, as Play services take a while to
# settle afterwards.
STEP="Play services restart"
adb shell am force-stop $PKG
launch
wait_log '\[boot\] UI ready' 60 || fail "blank screen: the web UI never became ready"
sleep 5
PID="$(adb shell pidof $PKG)"
GMS="$(adb shell pidof com.google.android.gms.persistent)"
[ -n "$PID" ] && [ -n "$GMS" ] || fail "not running: app '$PID', Play services '$GMS'"
adb shell kill -9 "$GMS"
sleep 5
[ "$(adb shell pidof com.google.android.gms.persistent)" != "$GMS" ] || fail "Play services were not restarted"
[ "$(adb shell pidof $PKG)" = "$PID" ] || fail "the app was killed together with Play services"

report notice "Smoke passed" "$OPENED"

# Informational: which health checks warn, on a finished install and on one
# whose model downloads all failed.
health() {
  adb shell am force-stop $PKG
  sleep 1
  launch >/dev/null
  wait_log '\[boot\] UI ready' 30
  sleep 5
  tap_text '[0-9]+ (health )?issue' || { report notice "Health: $1" "no issues shown"; return; }
  sleep 3
  tap_text '^Run checks' && sleep 8
  report notice "Health: $1" "$(nodes | sed -E 's/^[A-Za-z]+ \[[^ ]+ ?//' | grep . | sed -n '/^Run checks/,$p')"
}
health "models present, OCR off"
sed 's/"ocr_enabled": false/"ocr_enabled": true/' "$TMP/config.json" > "$TMP/config-ocr.json"
adb shell am force-stop $PKG
put_data "$TMP/config-ocr.json" config.json
adb shell rm -rf $CFGDIR/models
health "no models, OCR on"
echo "Emulator smoke passed"
