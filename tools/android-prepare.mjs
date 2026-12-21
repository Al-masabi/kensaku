// Prepares the Android project for a build (ANDROID_PLAN.md §4).
//
// `src-tauri/gen/android/` is generated (the repo's .gitignore excludes it) by
// `tauri android init` from the CLI template pinned in bun.lock, then the
// committed customization layer is applied on top:
//
//   ci/android/overlay/**        -> src-tauri/gen/android/**   (recursive copy)
//   ci/android/debug.keystore    -> src-tauri/gen/android/keystore/debug.keystore
//
// The overlay currently carries the fixed debug signing config; later Android
// phases add Kotlin (Quick Settings tiles, widget) and manifest entries here.
// Idempotent: skips `tauri android init` when gen/android already exists.

import { spawnSync } from "node:child_process";
import { cpSync, existsSync, mkdirSync, readdirSync, statSync } from "node:fs";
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

mkdirSync(join(genAndroid, "keystore"), { recursive: true });
cpSync(keystore, join(genAndroid, "keystore", "debug.keystore"));
console.log("[android-prepare] installed fixed debug keystore");
