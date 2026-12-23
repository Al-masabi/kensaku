#!/usr/bin/env bash
# Required emulator test (android.yml "emulator" job):
#   1. first launch on a fresh install shows the setup screen,
#   2. updating from a build that kept its data on shared storage keeps the
#      settings and indexes the same folders,
#   3. relaunch with a saved "launcher" config shows the home screen and the
#      config is rewritten to "app" (the 2026-12 white-screen freeze),
#   4. Back, then launching again into the still-running process, shows the UI,
#   5. the app's opener hands a PDF with an Arabic name and spaces to another
#      app that can read it,
#   6. "show in folder" opens the system Files app,
#   7. the app stays open when Google Play services restart.
source "$(dirname "$0")/emulator-lib.sh"

# --- 1. fresh install ------------------------------------------------------
STEP="first launch"
launch
wait_log 'boot: home shown' 60 || fail "the web UI never became ready"
wait_text 'Kensaku|Continue|Next|Welcome' 20 || fail "no setup text on screen"
FIRST="$(timings)"
report notice "Boot: fresh install" "$FIRST"
snap "fresh install"
adb shell ls $CFGDIR/kensaku.log >/dev/null || fail "the app does not keep its data in $CFGDIR:
$(adb shell "find /data/data/$PKG /data/media/0/Android/data -name kensaku.log 2>/dev/null")"

# --- 2. update from a build that kept its data on shared storage ------------
STEP="update from an older build"
adb shell am force-stop $PKG
adb shell pm clear $PKG
adb shell appops set $PKG MANAGE_EXTERNAL_STORAGE allow
OLD=/data/media/0/Android/data/$PKG
adb shell mkdir -p $OLD/files/kensaku
adb push "$TMP/config.json" $OLD/files/kensaku/config.json || fail "cannot seed the old data"
adb shell chown -R "$(adb shell stat -c %u /data/data/$PKG | tr -d '\r')" $OLD
adb shell chmod -R a+rwX $OLD
launch
wait_log 'boot: home shown' 60 || fail "blank screen after the update"
wait_text '^[1-9][0-9]* files?$' 60 || fail "the old settings were lost or nothing was indexed:
$(adb shell "ls -la $CFGDIR $OLD/files/kensaku")"
report notice "Update" "$(adb shell "ls $CFGDIR $OLD/files/kensaku")"
snap "after update"
adb shell pm clear $PKG
adb shell appops set $PKG MANAGE_EXTERNAL_STORAGE allow

# --- 3. relaunch with a saved launcher config ------------------------------
STEP="relaunch with a launcher config"
put_data "$TMP/config.json" config.json || fail "cannot seed the config: $PUT_DATA_ERROR"
put_models
launch
wait_log 'boot: home shown' 60 || fail "blank screen: the web UI never became ready"
adb shell cat $CFGDIR/config.json | tr -d ' \r\n' | grep -q '"app_mode":"app"' ||
  fail "launcher mode was not rewritten: $(adb shell cat $CFGDIR/config.json | head -c 600)"
adb shell cat $CFGDIR/config.json | tr -d ' \r\n' | grep -q '"auto_update":false' ||
  fail "auto-update was not switched off"
adb shell cat $CFGDIR/config.json | grep -q 'emulated/0/Download' ||
  fail "the seeded config was discarded: $(adb shell cat $CFGDIR/config.json | head -c 600)"
report notice "Boot: first scan" "$(timings)"
wait_text '^[1-9][0-9]* files?$' 60 || fail "nothing was indexed"
snap "relaunch launcher config"
# Let the scan commit and embed, so the next cold launch has an index to load.
sleep 15

STEP="cold relaunch with an index"
adb shell am force-stop $PKG
sleep 2
launch
wait_log 'boot: home shown' 60 || fail "blank screen: the web UI never became ready"
report notice "Boot: cold relaunch (index + model)" "$(timings)"
snap "cold relaunch"

# --- 4. Back, then launch into the live process ----------------------------
STEP="back then relaunch"
PID="$(adb shell pidof $PKG)"
[ -n "$PID" ] || fail "the app closed by itself after the cold relaunch"
# `finish` is what Back does before Android 12 and what the system does to a
# background activity; `am` cannot finish one, so ask the test hook to.
adb shell am start -n $PKG/.mob.OpenProbeActivity -e mode finish-main >/dev/null
sleep 3
launch
wait_text 'Recent|Search|Settings' 30 || fail "blank screen after relaunching into pid $PID"
[ "$(adb shell pidof $PKG)" = "$PID" ] || fail "the process restarted, so the case was not exercised"
report notice "Boot: relaunch into a live process" "$(timings)"
snap "relaunch live process"

# --- 5. open the PDF --------------------------------------------------------
STEP="open a PDF"
disable_pdf_viewers
bash "$HERE/test-viewer/build.sh" "$TMP/viewer.apk" || fail "test viewer does not build"
adb install -r "$TMP/viewer.apk" || fail "test viewer does not install"
mark
adb shell "am start -n $PKG/.mob.OpenProbeActivity -e mode view -e path '/storage/emulated/0/Download/$FIXTURE'" >/dev/null
wait_log "$FIXTURE_READ" 20 ||
  fail "the viewer did not get the file: $(since -s KensakuViewer KensakuOpen | tail -n 4)"
OPENED="$(since -s KensakuViewer | tail -n 1)"
snap "PDF opened"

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
snap "show in folder"

# --- 7. Play services restart ----------------------------------------------
# Android kills the clients of a dying content provider, so an app that holds
# one from Play services disappears whenever those restart or update. WebView
# before 116 leaks such a hold in every app (chromium 498fed5c48), which is why
# this runs on an image with a newer one. Last, as Play services take a while to
# settle afterwards.
STEP="Play services restart"
adb shell am force-stop $PKG
launch
wait_log 'boot: home shown' 60 || fail "blank screen: the web UI never became ready"
sleep 5
PID="$(adb shell pidof $PKG)"
GMS="$(adb shell pidof com.google.android.gms.persistent)"
[ -n "$PID" ] && [ -n "$GMS" ] || fail "not running: app '$PID', Play services '$GMS'"
adb shell kill -9 "$GMS"
sleep 5
[ "$(adb shell pidof com.google.android.gms.persistent)" != "$GMS" ] || fail "Play services were not restarted"
[ "$(adb shell pidof $PKG)" = "$PID" ] || fail "the app was killed together with Play services"

report notice "Launch test passed" "$OPENED"
