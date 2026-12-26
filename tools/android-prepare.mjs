// Prepares the Android project for a build (ANDROID_PLAN.md §4).
//
// `src-tauri/gen/android/` is generated (the repo's .gitignore excludes it) by
// `tauri android init` from the CLI template pinned in bun.lock, then the
// committed customization layer is applied on top:
//
//   ci/android/overlay/**        -> src-tauri/gen/android/**   (recursive copy)
//   ANDROID_KEYSTORE_BASE64      -> src-tauri/gen/android/keystore/upload.keystore
//   ci/android/debug.keystore    -> src-tauri/gen/android/keystore/debug.keystore
//
// The overlay carries the fixed signing config; the keystore itself comes from
// GitHub Secrets in CI and from the committed file otherwise (same
// certificate, so updates install over the old APK). Later Android phases add
// Kotlin (Quick Settings tiles, widget) and manifest entries here.
// Idempotent: skips `tauri android init` when gen/android already exists.

import { spawnSync } from "node:child_process";
import {
  cpSync,
  existsSync,
  mkdirSync,
  readFileSync,
  readdirSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const repoRoot = join(dirname(fileURLToPath(import.meta.url)), "..");
const genAndroid = join(repoRoot, "src-tauri", "gen", "android");
const overlay = join(repoRoot, "ci", "android", "overlay");
const keystore = join(repoRoot, "ci", "android", "debug.keystore");

function copyTree(from, to) {
  for (const entry of readdirSync(from)) {
    const src = join(from, entry);
    const dst = join(to, entry);
    if (statSync(src).isDirectory()) {
      mkdirSync(dst, { recursive: true });
      copyTree(src, dst);
    } else {
      cpSync(src, dst);
    }
  }
}

/// First file named `tail` under `dir`, breadth-first, depth-limited.
function findFile(dir, tail) {
  const queue = [{ dir, depth: 0 }];
  while (queue.length) {
    const { dir: current, depth } = queue.shift();
    let entries;
    try {
      entries = readdirSync(current, { withFileTypes: true });
    } catch {
      continue;
    }
    for (const entry of entries) {
      const path = join(current, entry.name);
      if (entry.isDirectory()) {
        if (depth < 12) queue.push({ dir: path, depth: depth + 1 });
      } else if (path.endsWith(tail)) {
        return path;
      }
    }
  }
  return null;
}

if (!existsSync(join(genAndroid, "app"))) {
  console.log("[android-prepare] generating src-tauri/gen/android via tauri android init");
  const init = spawnSync(
    "npx",
    ["tauri", "android", "init", "--ci", "--skip-targets-install"],
    { cwd: repoRoot, stdio: "inherit" },
  );
  if (init.status !== 0) {
    console.error("[android-prepare] tauri android init failed");
    process.exit(init.status ?? 1);
  }
} else {
  console.log("[android-prepare] src-tauri/gen/android already exists; skipping init");
}

if (!existsSync(join(genAndroid, "app"))) {
  console.error("[android-prepare] gen/android is still missing after init");
  process.exit(1);
}

console.log("[android-prepare] applying ci/android/overlay");
copyTree(overlay, genAndroid);

// Patch the generated manifest with the Kensaku storage scope
// (ANDROID_PLAN.md §3 "Phase 2 notes"). Marker-based → idempotent.
const manifestPath = join(genAndroid, "app", "src", "main", "AndroidManifest.xml");
if (!existsSync(manifestPath)) {
  console.error("[android-prepare] AndroidManifest.xml missing after init");
  process.exit(1);
}
let manifest = readFileSync(manifestPath, "utf8");
if (!manifest.includes("android.permission.MANAGE_EXTERNAL_STORAGE")) {
  const perms = [
    "    <!-- Kensaku storage scope (ANDROID_PLAN.md §3): primary = All Files Access (sideload APK) -->",
    '    <uses-permission android:name="android.permission.MANAGE_EXTERNAL_STORAGE" />',
    '    <uses-permission android:name="android.permission.READ_EXTERNAL_STORAGE" android:maxSdkVersion="32" />',
    '    <uses-permission android:name="android.permission.READ_MEDIA_IMAGES" />',
    '    <uses-permission android:name="android.permission.READ_MEDIA_AUDIO" />',
    '    <uses-permission android:name="android.permission.READ_MEDIA_VIDEO" />',
    "",
  ].join("\n");
  const anchor = '    <uses-permission android:name="android.permission.INTERNET" />';
  if (!manifest.includes(anchor)) {
    console.error("[android-prepare] manifest anchor not found; cannot add permissions");
    process.exit(1);
  }
  manifest = manifest.replace(anchor, `${anchor}\n${perms}`);
  console.log("[android-prepare] added storage permissions to AndroidManifest.xml");
}
if (!manifest.includes("android:requestLegacyExternalStorage")) {
  manifest = manifest.replace(
    "<application",
    '<application\n        android:requestLegacyExternalStorage="true"',
    1,
  );
  console.log("[android-prepare] enabled requestLegacyExternalStorage (API 29)");
}
// Register the app's File-based folder picker (StoragePlugin launches it;
// the SAF tree picker hides the storage root and Download — phone-test bug 4).
if (!manifest.includes("com.gochi.kensaku.mob.FolderPickerActivity")) {
  const activity =
    '    <activity android:name="com.gochi.kensaku.mob.FolderPickerActivity"' +
    ' android:exported="false"' +
    ' android:configChanges="orientation|screenSize|keyboardHidden" />';
  manifest = manifest.replace(/<application(\s[^>]*)?>/, (tag) => `${tag}\n${activity}`);
  console.log("[android-prepare] registered FolderPickerActivity");
}
// Read-only FileShareProvider: turns paths into content:// URIs so ACTION_VIEW
// intents can hand files to other apps (phone-test bug 7 — raw file:// is
// rejected and nothing opened). Serves only /storage and the app's own data.
// The authority must differ from the template's androidx FileProvider
// (`${applicationId}.fileprovider`): Android keeps only one provider per
// authority, and which one won depended on manifest order.
if (!manifest.includes("com.gochi.kensaku.mob.FileShareProvider")) {
  const provider =
    "    <provider\n" +
    '        android:name="com.gochi.kensaku.mob.FileShareProvider"\n' +
    '        android:authorities="com.gochi.kensaku.share"\n' +
    '        android:exported="false"\n' +
    '        android:grantUriPermissions="true" />';
  manifest = manifest.replace(/<application(\s[^>]*)?>/, (tag) => `${tag}\n${provider}`);
  console.log("[android-prepare] registered FileShareProvider");
}
// Debug-only open probe for the emulator smoke test (inert on release builds).
// WorkManager's foreground worker is a long-running data-sync operation on
// Android 10+, with a visible ongoing notification while Rust reconciles.
for (const permission of [
  "android.permission.FOREGROUND_SERVICE",
  "android.permission.FOREGROUND_SERVICE_DATA_SYNC",
]) {
  if (!manifest.includes(`android:name="${permission}"`)) {
    manifest = manifest.replace(
      '    <uses-permission android:name="android.permission.INTERNET" />',
      `    <uses-permission android:name="android.permission.INTERNET" />\n    <uses-permission android:name="${permission}" />`,
    );
  }
}
if (!manifest.includes("xmlns:tools=")) {
  manifest = manifest.replace("<manifest", '<manifest xmlns:tools="http://schemas.android.com/tools"');
}
if (!manifest.includes("androidx.work.impl.foreground.SystemForegroundService")) {
  const foregroundService =
    '    <service android:name="androidx.work.impl.foreground.SystemForegroundService"' +
    ' android:foregroundServiceType="dataSync" tools:node="merge" />';
  manifest = manifest.replace(/<application(\s[^>]*)?>/, (tag) => `${tag}\n${foregroundService}`);
}

if (!manifest.includes("com.gochi.kensaku.mob.OpenProbeActivity")) {
  const probe =
    '    <activity android:name="com.gochi.kensaku.mob.OpenProbeActivity"' +
    ' android:exported="true"' +
    ' android:theme="@android:style/Theme.NoDisplay" />';
  manifest = manifest.replace(/<application(\s[^>]*)?>/, (tag) => `${tag}\n${probe}`);
  console.log("[android-prepare] registered OpenProbeActivity");
}
writeFileSync(manifestPath, manifest);

// The launch window is drawn from the theme before any app code runs. Give it
// the app's background (light and night) instead of the Material default.
for (const variant of ["values", "values-night"]) {
  const themesPath = join(genAndroid, "app", "src", "main", "res", variant, "themes.xml");
  const themes = readFileSync(themesPath, "utf8");
  if (themes.includes("kensaku_background")) continue;
  const patched = themes.replace(
    /<style name="Theme\.[^>]*[^/]>/,
    (tag) =>
      `${tag}\n        <item name="android:windowBackground">@color/kensaku_background</item>`,
  );
  if (patched === themes) {
    console.error(`[android-prepare] no theme to patch in ${variant}/themes.xml`);
    process.exit(1);
  }
  writeFileSync(themesPath, patched);
  console.log(`[android-prepare] set the launch background in ${variant}/themes.xml`);
}

// Tesseract4Android (Arabic OCR on the device, ANDROID_PLAN.md §5 phase 4) is
// published on JitPack only, not Maven Central. The generated root build lists
// google() and mavenCentral() for every module; add JitPack beside them so the
// `cz.adaptech.tesseract4android` coordinate in the overlay resolves. The
// template's settings.gradle only does `include`, so allprojects is the place.
{
  const rootBuild = join(genAndroid, "build.gradle.kts");
  let root = readFileSync(rootBuild, "utf8");
  if (!root.includes("jitpack.io")) {
    const patched = root.replace(
      /allprojects\s*\{\s*repositories\s*\{/,
      (head) =>
        `${head}\n        // Kensaku: Tesseract4Android (Arabic OCR) is published on JitPack.` +
        `\n        maven { url = uri("https://jitpack.io") }`,
    );
    if (patched === root) {
      console.error("[android-prepare] no allprojects repositories block to add JitPack to");
      process.exit(1);
    }
    writeFileSync(rootBuild, patched);
    root = patched;
    console.log("[android-prepare] added the JitPack repository to build.gradle.kts");
  }
  if (!root.includes("jitpack.io")) {
    console.error("[android-prepare] JitPack repository missing from build.gradle.kts");
    process.exit(1);
  }
}

// Tesseract language data for the embedded library (ANDROID_PLAN.md §5 phase
// 4): `ara` + `eng` from the official `tessdata_fast` set (~1.4 + ~1.9 MB),
// bundled as APK assets so the first Arabic image is read with no network —
// the indexer is offline by design — and so the emulator tests do not depend
// on GitHub's CDN. TessOcr.kt copies them into <filesDir>/tesseract/tessdata
// on first use; a build without network keeps going and the app falls back to
// downloading them at runtime.
{
  const base = "https://github.com/tesseract-ocr/tessdata_fast/raw/main/";
  // Below these sizes the file is a truncated download or an error page.
  const files = { "ara.traineddata": 1_000_000, "eng.traineddata": 1_000_000 };
  const assets = join(genAndroid, "app", "src", "main", "assets", "tessdata");
  mkdirSync(assets, { recursive: true });
  let staged = 0;
  for (const [name, minBytes] of Object.entries(files)) {
    const target = join(assets, name);
    if (existsSync(target) && statSync(target).size >= minBytes) {
      staged += 1;
      continue;
    }
    try {
      const response = await fetch(base + name);
      if (!response.ok) throw new Error(`HTTP ${response.status}`);
      const bytes = Buffer.from(await response.arrayBuffer());
      if (bytes.length < minBytes) throw new Error(`only ${bytes.length} bytes`);
      writeFileSync(target, bytes);
      staged += 1;
      console.log(`[android-prepare] bundled ${name} (${bytes.length} bytes)`);
    } catch (error) {
      console.log(
        `[android-prepare] could not fetch ${name}: ${error.message} — ` +
          "the app will download it on first use instead",
      );
    }
  }
  console.log(`[android-prepare] Tesseract language files bundled: ${staged}/${Object.keys(files).length}`);
}

// ONNX Runtime's Android build links the shared C++ runtime
// (`-DANDROID_STL=c++_shared`, ANDROID_PLAN.md §5 phase 4), while its AAR
// carries only libonnxruntime.so. Copy the NDK's libc++_shared.so into
// jniLibs for the two ABIs this project builds, so the loader finds it; the
// Gradle `pickFirsts` rule makes it harmless when a future AAR ships its own.
{
  const ndkRoot = process.env.ANDROID_NDK_HOME
    ? process.env.ANDROID_NDK_HOME
    : process.env.ANDROID_HOME
      ? join(process.env.ANDROID_HOME, "ndk")
      : null;
  const triples = { "arm64-v8a": "aarch64-linux-android", "x86_64": "x86_64-linux-android" };
  let staged = 0;
  for (const [abi, triple] of Object.entries(triples)) {
    const source = ndkRoot
      ? findFile(ndkRoot, join("sysroot", "usr", "lib", triple, "libc++_shared.so"))
      : null;
    if (!source) {
      console.log(`[android-prepare] libc++_shared.so for ${abi} not found under the NDK`);
      continue;
    }
    const target = join(genAndroid, "app", "src", "main", "jniLibs", abi);
    mkdirSync(target, { recursive: true });
    cpSync(source, join(target, "libc++_shared.so"));
    staged += 1;
  }
  if (staged) console.log(`[android-prepare] staged libc++_shared.so for ${staged} ABI(s)`);
}

// Signing identity (ANDROID_PLAN.md §4). CI passes the keystore in
// ANDROID_KEYSTORE_BASE64 (GitHub Secrets) so the key is not read from the
// repository; the Gradle signing config picks the decoded file up through
// keystore/upload.keystore. Without the secret the committed
// ci/android/debug.keystore is used — the same certificate — so a build still
// runs locally and every APK keeps installing over the previous one.
mkdirSync(join(genAndroid, "keystore"), { recursive: true });
const uploadKeystore = join(genAndroid, "keystore", "upload.keystore");
const keystoreBase64 = (process.env.ANDROID_KEYSTORE_BASE64 ?? "").replace(/\s+/g, "");
if (keystoreBase64) {
  const bytes = Buffer.from(keystoreBase64, "base64");
  if (bytes.length < 100) {
    console.error("[android-prepare] ANDROID_KEYSTORE_BASE64 does not decode to a keystore");
    process.exit(1);
  }
  writeFileSync(uploadKeystore, bytes, { mode: 0o600 });
  for (const name of ["ANDROID_KEYSTORE_PASSWORD", "ANDROID_KEY_ALIAS"]) {
    if (!process.env[name]) {
      console.error(`[android-prepare] ANDROID_KEYSTORE_BASE64 is set but ${name} is empty`);
      process.exit(1);
    }
  }
  console.log("[android-prepare] using the signing keystore from ANDROID_KEYSTORE_BASE64");
} else {
  if (existsSync(uploadKeystore)) rmSync(uploadKeystore, { force: true });
  cpSync(keystore, join(genAndroid, "keystore", "debug.keystore"));
  console.log(
    "[android-prepare] ANDROID_KEYSTORE_BASE64 not set: using the committed debug keystore (same certificate)",
  );
}
