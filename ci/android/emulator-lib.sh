#!/usr/bin/env bash
# Shared by the emulator tests (android.yml): emulator-launch.sh, which is
# required, and emulator-ui.sh, which is not.
#
# "The process is alive" is not proof of a working launch: the white-screen
# freeze kept a live process with an empty window. The checks therefore read
# text out of the web page.
#
# Screenshots, UI dumps and the full logcat go to $OUT, uploaded as an artifact.
# Annotations carry only the reason and short measurements.
set -uo pipefail

PKG=com.gochi.kensaku
ACTIVITY=$PKG/.MainActivity
CFGDIR=/data/data/$PKG/files/kensaku
FIXTURE="resume نسخة نهائية 2026.pdf"
FIXTURE_READ="KensakuViewer.*read type=application/pdf head=%PDF-1.4 name=$FIXTURE"
TMP="${RUNNER_TEMP:-/tmp}"
OUT="${GITHUB_WORKSPACE:-$PWD}/emulator-out"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STEP="setup"
SNAPS=0
mkdir -p "$OUT"

# A dropped connection makes adb print nothing, which the checks would read as
# "the app is not running". Note the drop, reconnect and repeat the command.
adb() {
  local err code
  err="$(mktemp)"
  command adb "$@" 2> "$err"
  code=$?
  if [ $code -ne 0 ] && grep -qE '^(adb|error): .*(device|closed|connect|protocol)' "$err"; then
    echo "$(date -u +%T) [$STEP] adb $(printf "%s " "$@" | cut -c1-80): $(head -n 1 "$err")" >> "$OUT/adb-drops.txt"
    command adb wait-for-device
    sleep 1
    command adb "$@" 2> "$err"
    code=$?
  fi
  cat "$err" >&2
  rm -f "$err"
  return $code
}

# The device log is never cleared: `mark` starts a new section, `since` prints it.
SINCE=0.000
mark() {
  SINCE="$(adb shell date +%s.%N | tr -d '\r' | grep -oE '^[0-9]+\.[0-9]{3}')" ||
    SINCE="$(adb shell date +%s | tr -d '\r').000"
}
since() { adb logcat -t "$SINCE" "$@"; }

escape() { sed -e 's/%/%25/g' | sed -e ':a;N;$!ba;s/\r//g;s/\n/%0A/g'; }
# GitHub cuts an annotation at 4096 bytes, line breaks included.
report() { echo "::$1 title=$2::$(printf '%s' "$3" | head -c 3900 | escape)"; }

# snap <name>: screenshot and UI dump, numbered in the order they were taken.
snap() {
  SNAPS=$((SNAPS + 1))
  local base
  base="$OUT/$(printf '%02d' $SNAPS)-${1// /-}"
  adb exec-out screencap -p > "$base.png"
  dump_ui > "$base.xml"
}

fail() {
  echo "FAILED at [$STEP]: $1"
  snap "FAILED $STEP"
  {
    adb shell dumpsys activity exit-info $PKG
    adb logcat -d -b events | grep $PKG
    adb logcat -d -b crash
    adb shell "cat $CFGDIR/crash.log $CFGDIR/kensaku.log"
  } > "$OUT/why-the-process-ended.txt" 2>&1
  report error "Failed: $STEP" "$1
--- focus
$(adb shell dumpsys window | grep mCurrentFocus)
--- how the app exited, latest first
$(adb shell dumpsys activity exit-info $PKG | grep -E 'timestamp=|process=|description=' |
  paste -d' ' - - - | tr -s ' ' | grep "process=$PKG " | head -n 4 | cut -c1-330)
--- running: $(adb shell pidof $PKG); adb drops: $(cat "$OUT/adb-drops.txt" 2>/dev/null | tail -n 3)
--- Android crash buffer
$(adb logcat -d -b crash -t 80 | tail -n 35)
--- runtime exceptions
$(adb logcat -d -t 250 -s AndroidRuntime:E System.err:E | tail -n 45)
--- milestones
$(timings)
--- screen
$(nodes | grep -vE '^(View|FrameLayout|LinearLayout) [^ ]+ $' | head -c 2000)"
  exit 1
}

# All text the accessibility tree exposes, which includes the web page.
# Not on shared storage: the app watches it and would index the screen text.
dump_ui() {
  adb shell rm -f /data/local/tmp/ui.xml >/dev/null 2>&1
  adb shell uiautomator dump /data/local/tmp/ui.xml >/dev/null 2>&1
  adb shell cat /data/local/tmp/ui.xml 2>/dev/null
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
    if since | grep -qE "$1"; then return 0; fi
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
PUT_DATA_ERROR=""
put_data() {
  PUT_DATA_ERROR=""
  adb push "$1" /data/local/tmp/put >/dev/null || {
    PUT_DATA_ERROR="adb push failed for $1"
    return 1
  }
  local output
  if output="$(adb shell "cat /data/local/tmp/put | run-as $PKG sh -c 'mkdir -p files/kensaku/models && cat > files/kensaku/$2'" 2>&1)"; then
    return 0
  fi
  PUT_DATA_ERROR="$output"
  return 1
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
  mark
  adb shell am start -W -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n $ACTIVITY
}

# Milestones of the last launch, in ms since Android started the activity.
timings() {
  since -v epoch | python3 -c '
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

# cold_starts <launches> <file>: starts the installed build that often and adds
# the app's own milestones to the file. They are what the Health page shows, so
# this works on a release build. Needs adb root.
cold_starts() {
  local log="$CFGDIR/kensaku.log" run deadline
  for run in $(seq "$1"); do
    adb shell am force-stop "$PKG"
    sleep 3
    adb shell "echo > $log"
    launch >/dev/null
    deadline=$((SECONDS + 60))
    until adb shell cat "$log" | grep -q 'boot: home painted'; do
      [ $SECONDS -lt $deadline ] || { echo "launch $run never painted the home"; return 1; }
      sleep 1
    done
    sleep 2
    adb shell cat "$log" >> "$2"
  done
}

# startup_table <file> [<file to compare with>]: the median of every milestone,
# with the fastest and slowest launch.
startup_table() {
  python3 - "$@" <<'PY'
import re, statistics, sys
def read(path):
    times = {}
    for name, at in re.findall(r"boot: (.+) at (\d+)ms", open(path).read()):
        times.setdefault(name, []).append(int(at))
    return times
def cell(all_at):
    if not all_at:
        return "-"
    return f"{round(statistics.median(all_at))} ({min(all_at)}-{max(all_at)})"
now, before = read(sys.argv[1]), read(sys.argv[2]) if len(sys.argv) > 2 else None
names = sorted(now, key=lambda name: statistics.median(now[name]))
names += [name for name in before or {} if name not in now]
for name in names:
    was = f"{cell(before.get(name)):>17}  ->" if before is not None else ""
    print(f"{was} {cell(now.get(name)):>17}  {name}")
PY
}

# A finished setup. Every field without a serde default is required: a config that misses one
# counts as corrupt and is replaced by defaults, which would pass this step
# without testing anything. The watched folder is checked below to catch that.
cat > "$TMP/config.json" <<'JSON'
{"is_setup_complete": true, "first_scan_done": true, "app_mode": "launcher",
 "auto_update": true, "auto_install_updates": true, "ocr_enabled": false, "theme": "dark",
 "watched_dirs": ["/storage/emulated/0/Download"], "excluded_dirs": [".git"],
 "excluded_extensions": [], "shortcut": "Alt+Space", "max_results": 50}
JSON

# Part of a finished setup, and what a real launch has to load.
put_models() {
  local f
  for f in model.safetensors tokenizer.json config.json; do
    curl -fsSL --retry 3 -o "$TMP/$f.model" "https://huggingface.co/minishlab/potion-base-8M/resolve/main/$f" &&
      put_data "$TMP/$f.model" "models/$f" ||
      echo "::warning::model file $f not available; launch timing excludes the model"
  done
}

# With a second viewer installed (Drive has one) Android asks which to use.
disable_pdf_viewers() {
  local other
  for other in $(adb shell cmd package query-activities --brief -a android.intent.action.VIEW \
    -c android.intent.category.DEFAULT -d content://x/y -t application/pdf | grep / | cut -d/ -f1 | sort -u); do
    adb shell pm disable-user --user 0 "$other" >/dev/null
  done
}

# --- setup -----------------------------------------------------------------
adb root >/dev/null
sleep 2
adb wait-for-device
adb logcat -G 8M
trap 'adb logcat -d -v threadtime > "$OUT/logcat.txt"' EXIT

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

