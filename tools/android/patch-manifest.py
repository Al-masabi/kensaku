#!/usr/bin/env python3
"""Adds the permissions Kensaku needs to the Tauri-generated Android manifest.

`tauri android init` regenerates `src-tauri/gen/android` (it is gitignored), so
the permissions live here and are re-applied on every build instead of being
hand-edited into generated files.

- MANAGE_EXTERNAL_STORAGE: the indexer walks user-chosen folders on shared
  storage (Documents, Download). Scoped access is not enough for a file search
  app; the user grants it once in system settings.
- READ_EXTERNAL_STORAGE (<= API 32): pre-Android-11 devices.
- POST_NOTIFICATIONS: indexing progress notice (Android 13+).
"""
import pathlib
import re
import sys

MANIFEST = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else
                        "src-tauri/gen/android/app/src/main/AndroidManifest.xml")

PERMISSIONS = [
    '<uses-permission android:name="android.permission.MANAGE_EXTERNAL_STORAGE" />',
    '<uses-permission android:name="android.permission.READ_EXTERNAL_STORAGE" android:maxSdkVersion="32" />',
    '<uses-permission android:name="android.permission.POST_NOTIFICATIONS" />',
]

text = MANIFEST.read_text(encoding="utf-8")
if not re.search(r"<manifest\b", text):
    sys.exit(f"{MANIFEST}: no <manifest> element; unexpected template")

missing = [p for p in PERMISSIONS if p not in text]
if missing:
    text = re.sub(r"(<manifest\b[^>]*>)", r"\1\n    " + "\n    ".join(missing), text, count=1)

if "android:requestLegacyExternalStorage" not in text:
    text = re.sub(r"<application\b", '<application\n        android:requestLegacyExternalStorage="true"', text, count=1)

MANIFEST.write_text(text, encoding="utf-8")
print(f"patched {MANIFEST}: {len(missing)} permission(s) added")
