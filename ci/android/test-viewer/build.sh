#!/usr/bin/env bash
# Builds the test viewer APK with the plain SDK tools. Usage: build.sh <out.apk>
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
out="$1"
work="$(mktemp -d)"
tools="$(ls -d "$ANDROID_HOME"/build-tools/* | sort -V | tail -n 1)"
jar="$(ls -d "$ANDROID_HOME"/platforms/android-*/android.jar | sort -V | tail -n 1)"

mkdir "$work/classes"
javac -nowarn --release 8 -cp "$jar" -d "$work/classes" "$here/ViewActivity.java"
"$tools/d8" --min-api 24 --lib "$jar" --output "$work" "$work"/classes/com/gochi/kensaku/testviewer/*.class
"$tools/aapt2" link -I "$jar" --manifest "$here/AndroidManifest.xml" -o "$work/unsigned.apk"
(cd "$work" && zip -q unsigned.apk classes.dex)
"$tools/zipalign" -f 4 "$work/unsigned.apk" "$work/aligned.apk"
"$tools/apksigner" sign --ks "$here/../debug.keystore" --ks-pass pass:android \
  --ks-key-alias androiddebugkey --key-pass pass:android --out "$out" "$work/aligned.apk"
