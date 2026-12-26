#!/usr/bin/env bash
# Indexing and content search on Android (android.yml "emulator-index" job).
# The whole shared storage is watched, as on a real phone, so the walk and the
# watcher also meet the folders no app may read (Android/data).
#   1. words inside PDF, DOCX and text files, Arabic and English, find the file,
#   2. new, renamed and deleted files show up while the app is open,
#   3. the same after they changed while the app was closed.
source "$(dirname "$0")/emulator-lib.sh"

python3 -c 'import websocket' 2>/dev/null ||
  pip install -q --break-system-packages websocket-client >/dev/null 2>&1
DOCS=/sdcard/Documents
FIXTURES=src-tauri/tests/fixtures/documents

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

# stdin is closed so that adb does not eat the list of queries below.
found() { python3 "$HERE/search.py" "$(adb shell pidof $PKG)" "$@" 2>&1; } </dev/null

# expect <query> <file name or nothing> <seconds>
LOG=""
expect() {
  local start=$SECONDS got=""
  while :; do
    got="$(found "$1" | tail -n 1)"
    [ "$got" = "$2" ] && break
    if [ $((SECONDS - start)) -ge "$3" ]; then
      LOG+="WRONG  $1 -> [$got], expected [$2]
"
      return 1
    fi
    sleep 1
  done
  LOG+="ok  $1 -> ${2:-nothing} ($((SECONDS - start)) s)
"
}

# why_alive <when>: what Android and WorkManager say about the process.
why_alive() {
  report notice "Process state $1" "pid: $(adb shell pidof "$PKG")
--- importance
$(adb shell dumpsys activity processes "$PKG" | grep -E 'ProcessRecord|oom adj|oom: max|curProcState|adjType|adjSource|hasForegroundServices|mHasForegroundServices|fgServiceTypes|Services:|- ServiceRecord' | cut -c1-170 | head -n 16)
--- services
$(adb shell dumpsys activity services "$PKG" | grep -E 'ServiceRecord|isForeground|startRequested|createTime' | cut -c1-170 | head -n 8)
--- jobs
$(adb shell dumpsys jobscheduler "$PKG" | grep -E 'JOB #|Running for|Enqueue time|Run time|Unsatisfied|foreground' | cut -c1-170 | head -n 16)
--- workers
$(adb logcat -d -v time | grep -E 'KensakuIndexWork|WM-WorkerWrapper.*kensaku|WM-SystemFgDispatcher.*(Started|Stopping)|LockBusy|ActivityManager: Killing.*kensaku|Start proc.*kensaku' | cut -c1-230 | tail -n 24)"
}

STEP="index the documents"
adb shell mkdir -p $DOCS
for f in "$FIXTURES"/*.pdf "$FIXTURES"/*.docx "$FIXTURES"/*.txt; do
  adb push "$f" $DOCS/ >/dev/null || fail "cannot push $f"
done
# Search by meaning is off: it adds similar files, and this checks exact words.
sed 's#/storage/emulated/0/Download#/storage/emulated/0#; s#"theme"#"semantic_enabled": false, "theme"#' \
  "$TMP/config.json" > "$TMP/config-all.json"
put_data "$TMP/config-all.json" config.json || fail "cannot seed the config: $PUT_DATA_ERROR"
launch
wait_log 'boot: home shown' 60 || fail "blank screen: the web UI never became ready"
wait_log 'boot: background scan finished' 120 || fail "the first scan did not finish"

# Phase 4: the OCR runtime is packaged in the APK and the Rust core finds it
# (ANDROID_PLAN.md §5). The probe logs the path it loaded, or why it could not.
STEP="OCR runtime inside the APK"
wait_log '\[Kensaku OCR\] ONNX Runtime loaded' 60 ||
  fail "the ONNX Runtime packaged in the APK did not load: $(since | grep 'Kensaku OCR' | head -n 1)"
report notice "OCR runtime" "$(since | grep -m1 'Kensaku OCR' | cut -c1-220)"

STEP="release install-over preserves app data"
printf 'upgrade-marker-keeps-data\n' > "$TMP/upgrade-marker.txt"
put_data "$TMP/upgrade-marker.txt" upgrade-marker.txt || fail "cannot seed the upgrade marker"
adb shell am force-stop "$PKG"
RELEASE_APK="$(find "${GITHUB_WORKSPACE:-$PWD}/release-apk" -type f -name '*.apk' | head -1)"
[ -n "$RELEASE_APK" ] || fail "x86_64 release APK artifact is missing"
adb install -r "$RELEASE_APK" || fail "release APK did not install over debug"
MARKER="$(adb shell cat "/data/user/0/$PKG/files/kensaku/upgrade-marker.txt" 2>/dev/null | tr -d '\r')"
[ "$MARKER" = "upgrade-marker-keeps-data" ] || fail "release upgrade lost app data: [$MARKER]"
launch
wait_text 'Recent|Search|Settings' 60 || fail "release APK did not launch"
tap_text 'widget\.(EditText|AutoCompleteTextView)' || fail "release APK search field is unavailable"
adb shell input text reimbursement
wait_text '^1 result$' 30 || fail "release APK did not search indexed document content"

STEP="startup time of the release build"
WHY="$(cold_starts 7 "$TMP/startup.txt")" || fail "$WHY"
report notice "Release startup, median of 7 cold starts (ms)" "$(startup_table "$TMP/startup.txt")"

# Restore the debuggable build only for the DevTools-backed detailed assertions
# below; update installs must retain the same private data in both directions.
adb shell am force-stop "$PKG"
adb install -r "$APK" || fail "debug APK did not reinstall after release search"
launch
wait_log '\[boot\] UI ready' 60 || fail "debug APK did not relaunch after release test"

STEP="content search"
BAD=""
while read -r file query; do
  expect "$query" "$file" 20 || BAD=1
done <<'LIST'
browser-amiri.pdf النخيل
browser-amiri.pdf المصروفات
phone-naskh.pdf القحطاني
phone-naskh.pdf مدينة طرابلس
receipt-python.pdf الياسمين
receipt-python.pdf الأنصاري
handbook.pdf reimbursement
rasala.docx الزهراني
minutes.docx greenhouse
mulahazat.txt البستنة
shopping.txt tarpaulin
LIST
report notice "Content search" "$LOG"
snap "content search"
[ -z "$BAD" ] || fail "some files are not found by their content:
$LOG"

STEP="WorkManager indexes while the app process is closed"
adb shell am start -n "$PKG/.mob.OpenProbeActivity" -e mode schedule-index >/dev/null ||
  fail "could not schedule the deterministic background-index work"
adb shell input keyevent KEYCODE_HOME
sleep 2
why_alive "before am kill"
adb shell am kill "$PKG"
sleep 2
[ -z "$(adb shell pidof "$PKG" | tr -d '\r')" ] || {
  why_alive "2 s after am kill"
  # Tells a slow stop from something that keeps holding the process.
  sleep 20
  adb shell am kill "$PKG"
  sleep 2
  why_alive "after a second am kill, 24 s later"
  fail "the app process did not stop before the background work"
}
printf 'background-work-close-token\n' > "$TMP/background-work.txt"
adb push "$TMP/background-work.txt" "$DOCS/background-work.txt" >/dev/null ||
  fail "could not add the closed-app indexing fixture"
wait_log 'KensakuIndexWork.*background reconcile completed' 150 || {
  why_alive "when the closed-app job was given up"
  fail "WorkManager did not complete the closed-app Rust index scan"
}
why_alive "after the closed-app job"
# Opening the app scans too, so ask before that what the job itself has read.
SCAN="$(adb shell cat "$CFGDIR/crawl-last.json" | tr -d ' \r\n')"
report notice "What the closed-app job read" "$SCAN"
grep -qE '"new_files":[1-9]' <<< "$SCAN" || fail "the job finished without reading the new file: $SCAN"
launch
wait_log '\[boot\] UI ready' 60 || fail "app did not reopen after the WorkManager scan"
expect background-work-close-token background-work.txt 60 ||
  fail "content written while the app process was closed was not searchable"

# The window and the job share one process here. Many new files keep the scan
# busy, so that both want the index at the same moment.
STEP="WorkManager and the open app share one index"
# Safe here: the job is only scheduled after this stop.
adb shell am force-stop "$PKG"
mkdir -p "$TMP/both"
for n in $(seq 1 1500); do printf 'shared note %s\n' "$n"; done | split -l 1 -a 4 - "$TMP/both/note-"
for f in "$TMP"/both/note-*; do mv "$f" "$f.txt"; done
printf 'both-running-token\n' > "$TMP/both/both-running.txt"
adb push "$TMP/both" "$DOCS/" >/dev/null || fail "cannot add the files for the shared scan"
launch
adb shell am start -n "$PKG/.mob.OpenProbeActivity" -e mode schedule-index -e delay 0 >/dev/null
wait_log 'KensakuIndexWork.*background reconcile started' 60 || fail "the job did not start next to the open app"
PID="$(adb shell pidof "$PKG" | tr -d '\r')"
wait_log 'KensakuIndexWork.*background reconcile completed' 150 || fail "the job did not finish next to the open app"
wait_log '\[boot\] UI ready' 60 || fail "the app did not become ready next to the job"
expect both-running-token both-running.txt 60 ||
  fail "a file indexed while the app and the job ran was not found:
$LOG"
[ "$(adb shell pidof "$PKG" | tr -d '\r')" = "$PID" ] || fail "the process ended while the job ran"
BOTH="$(since -v time | grep -E 'KensakuIndexWork|UI ready|full-text index open|background scan finished|Finished initial|LockBusy|Failed to create' | cut -c1-200)"
report notice "The app and the job together" "$BOTH"
grep -qE 'LockBusy|Failed to create' <<< "$BOTH" && fail "the index was opened twice:
$BOTH"
adb shell rm -r "$DOCS/both"

# prepare, change, check <tag>: one new, one renamed and one deleted file. Words, not names,
# are searched, so a hit means the content was read.
prepare() {
  printf 'keeper %sren\n' "$1" > "$TMP/r.txt"
  printf 'goner %sdel\n' "$1" > "$TMP/d.txt"
  adb push "$TMP/r.txt" "$DOCS/before-$1.txt" >/dev/null
  adb push "$TMP/d.txt" "$DOCS/trash-$1.txt" >/dev/null
}
change() {
  printf 'زعفران %snew\n' "$1" > "$TMP/n.txt"
  adb push "$TMP/n.txt" "$DOCS/fresh-$1.txt" >/dev/null
  adb shell mv "$DOCS/before-$1.txt" "$DOCS/after-$1.txt"
  adb shell rm "$DOCS/trash-$1.txt"
}
check() {
  expect "${1}new" "fresh-$1.txt" 60 || BAD=1
  expect "${1}ren" "after-$1.txt" 60 || BAD=1
  expect "${1}del" "" 60 || BAD=1
}

STEP="changes while the app is open"
LOG=""
prepare open
expect openren before-open.txt 60 || BAD=1
expect opendel trash-open.txt 60 || BAD=1
change open
check open
report notice "Changes while the app is open" "$LOG
$(since -s RustStdoutStderr | grep -i watcher | tail -n 5)"
[ -z "$BAD" ] || fail "a change was missed while the app was open:
$LOG
$(since | grep -i 'Kensaku Watcher' | tail -n 8)"

STEP="changes while the app is closed"
LOG=""
prepare shut
expect shutren before-shut.txt 60 || BAD=1
expect shutdel trash-shut.txt 60 || BAD=1
sleep 5
adb shell am force-stop $PKG
sleep 2
change shut
launch
wait_log 'boot: home shown' 60 || fail "blank screen: the web UI never became ready"
check shut
report notice "Changes while the app was closed" "$LOG"
snap "after closed changes"
[ -z "$BAD" ] || fail "a change made while the app was closed was missed:
$LOG"

# Phase 3 leftover, measured here: eco mode is supposed to slow the crawl while
# the phone lives on its battery (ANDROID_PLAN.md §5 row 3, "battery pacing via
# BatteryManager"). The emulator can fake that state, so this asserts the whole
# chain instead of trusting it: Android says "discharging" -> MainActivity
# publishes it before Rust starts -> the Rust core reads it and paces.
STEP="eco mode paces the scan while the phone is on battery"
# Both halves of the state, so the test does not depend on how the emulator's
# dumpsys derives "status" from "unplugged": 3 = BATTERY_STATUS_DISCHARGING.
adb shell dumpsys battery unplug
adb shell dumpsys battery set status 3
# The seed config is a hand-written minimum, so crawl_mode is absent and serde
# fills in the default; add the key instead of replacing a default that is not
# there. An app-written config that already carries it is left alone.
sed 's#^{#{"crawl_mode": "eco",#' "$TMP/config-all.json" > "$TMP/config-eco.json"
grep -q '"crawl_mode": "eco"' "$TMP/config-eco.json" ||
  fail "could not add crawl_mode=eco to the seed config: $(head -c 200 "$TMP/config-eco.json")"
printf 'eco-pacing-token\n' > "$TMP/eco-pacing.txt"
adb shell am force-stop "$PKG"
put_data "$TMP/config-eco.json" config.json || fail "cannot seed the eco config: $PUT_DATA_ERROR"
adb push "$TMP/eco-pacing.txt" "$DOCS/eco-pacing.txt" >/dev/null ||
  fail "cannot push the eco pacing fixture"
launch
wait_log '\[Kensaku pacing\]' 180 || {
  BATTERY="$(since | grep -iE 'KensakuBoot.*battery|Kensaku pacing|on_battery' | tail -n 8)"
  adb shell dumpsys battery reset
  fail "eco mode never reported a pacing decision while the emulator was unplugged:
$BATTERY"
}
PACING="$(since | grep -m1 '\[Kensaku pacing\]' | tr -s ' ')"
report notice "Battery pacing" "$PACING"
# The state must be known before Rust's first scan, not only after the
# broadcast that arrives once the directories are already being walked.
EARLY="$(since | grep -n 'battery on battery (before Rust starts)' | head -n 1 | cut -d: -f1)"
RUST="$(since | grep -n 'boot: rust entry' | head -n 1 | cut -d: -f1)"
grep -q 'eco pacing on' <<< "$PACING" ||
  fail "the crawl read the battery state wrong: $PACING"
grep -q 'on battery true' <<< "$PACING" ||
  fail "the crawl did not see the unplugged battery: $PACING"
[ -n "$EARLY" ] && [ -n "$RUST" ] && [ "$EARLY" -lt "$RUST" ] ||
  fail "the battery state was not published before Rust started (battery line ${EARLY:-missing}, rust entry ${RUST:-missing})"
adb shell dumpsys battery reset
# Pacing is a delay per file, not a stop: the file still has to be indexed.
expect eco-pacing-token eco-pacing.txt 180 ||
  fail "the paced scan did not index the new file:
$LOG"

# Phase 4: Arabic OCR happens in the embedded Tesseract (Tesseract4Android),
# because there is no `tesseract` binary on Android and the bake-off measured
# Tesseract at mean CER 0.16 against PP-OCRv5's 0.40 (ANDROID_PLAN.md §5).
# Everything above runs with OCR off, so this last step switches the watched
# folder to Pictures, turns OCR on, and pushes one clean Arabic image: the
# bridge (Rust → Kotlin plugin → Tesseract) must log a read, and the words it
# read must be searchable — that is the whole point of the phase.
STEP="Tesseract4Android reads Arabic on the device"
adb shell mkdir -p /sdcard/Pictures
adb push tools/arabic-ocr-spike/fixtures/clean_simple.png /sdcard/Pictures/arabic-check.png >/dev/null ||
  fail "cannot push the Arabic OCR fixture"
# A page the way a phone stores a photo: pixels sideways, EXIF Orientation=6
# (tools/arabic-ocr-spike/photo_fixture.py). Tesseract reads pixels and ignores
# the tag, so this file is readable only if the bridge applies the rotation.
adb push ci/android/fixtures/arabic-rotated-photo.jpg /sdcard/Pictures/ >/dev/null ||
  fail "cannot push the rotated photo fixture"
# The shape a real capture has: the page covers part of the frame, sits on a
# cluttered desk under uneven light, and its letters are ~20 px once the image
# is scaled for Tesseract (tools/arabic-ocr-spike/photo_of_page_fixture.py).
# It pins how far the reader may shrink the photo: at 1400 px the same page
# reads nothing, so a future "make it faster" that over-downscales fails here
# instead of on the user's photos.
adb push ci/android/fixtures/page-across-the-room.jpg /sdcard/Pictures/ >/dev/null ||
  fail "cannot push the page-across-the-room fixture"
sed 's#"ocr_enabled": false#"ocr_enabled": true#; s#/storage/emulated/0/Download#/storage/emulated/0/Pictures#' \
  "$TMP/config.json" > "$TMP/config-tess.json"
adb shell am force-stop "$PKG"
put_data "$TMP/config-tess.json" config.json || fail "cannot seed the OCR config: $PUT_DATA_ERROR"
launch
wait_log 'boot: background scan finished' 240 || fail "the scan with OCR on did not finish"
wait_log 'tesseract4android read' 180 || {
  OCRLOG="$(since | grep -E 'Kensaku OCR|TessOcr|KensakuOcr|tesseract' | tail -n 12)"
  fail "the embedded Tesseract never read the image (Rust → Kotlin plugin → Tesseract):
$OCRLOG"
}
report notice "Tesseract4Android on the emulator" \
  "$(since | grep -E 'tesseract4android read|KensakuOcr|Kensaku OCR' | cut -c1-220)"

# And it is one engine, not one engine per image: `TessBaseAPI.init()` loads
# ara+eng and builds the recogniser state, so doing that per photo is what made
# a phone's "reading inside documents" crawl. Fewer engines than images means
# the pool handed an engine over instead of building a new one.
STEP="one Tesseract engine is reused instead of rebuilt per image"
ENGINES="$(since | grep -c 'KensakuOcr.*tesseract engine #')"
READS="$(since | grep -c 'tesseract4android read')"
[ "${READS:-0}" -ge 2 ] ||
  fail "fewer than two images were read ($READS), so engine reuse cannot be shown"
[ "${ENGINES:-0}" -lt "${READS:-0}" ] ||
  fail "every image built its own Tesseract engine ($ENGINES engine(s) for $READS image(s)): the model load is being paid per file again"
report notice "Tesseract engine reuse" "$ENGINES engine(s) for $READS image(s)"
LOG=""
expect كينساكو arabic-check.png 90 ||
  fail "the Arabic text read from the image is not searchable:
$LOG
$(since | grep -E 'tesseract|Kensaku OCR' | tail -n 6)"
report notice "Arabic OCR search" "$LOG"

STEP="a photo stored sideways keeps its text"
LOG=""
expect المنتصف arabic-rotated-photo.jpg 120 ||
  fail "the rotated photo (EXIF Orientation=6) is not searchable, so the text is
being read sideways — the bridge must apply the EXIF rotation before Tesseract:
$LOG
$(since | grep -E 'tesseract|Kensaku OCR' | tail -n 6)"
report notice "Rotated photo search" "$LOG"

STEP="a page photographed from a step away keeps its words"
LOG=""
expect ديسمبر page-across-the-room.jpg 120 ||
  fail "a page photographed from a step away is not searchable: either the
reader shrank the image past the size its letters need (MAX_LONG_SIDE in
TessOcr.kt) or recognition is not reading a page that fills part of the frame:
$LOG
$(since | grep -E 'tesseract|Kensaku OCR' | tail -n 6)"
report notice "Photo of a page, OCR" "$LOG"
snap "arabic ocr"
