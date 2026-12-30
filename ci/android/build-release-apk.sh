#!/usr/bin/env bash
# Optimized, arm64 release APK. Release signing deliberately reuses the fixed
# debug identity so it upgrades existing sideload installs without data loss.
set -euo pipefail
export CARGO_PROFILE_RELEASE_OPT_LEVEL=3
TARGET="${1:-aarch64}"
bun run tauri android build --target "$TARGET"
