#!/usr/bin/env bash
# Builds the debug APK for one Rust target and, on failure, repeats the compiler
# errors as an annotation, which is readable without downloading the job log.
set -uo pipefail
# Kensaku's own code is unoptimised in the dev profile, which makes loading the
# embedding model and indexing several times slower on a phone.
export CARGO_PROFILE_DEV_OPT_LEVEL=2
log="$(mktemp)"
if bun run tauri android build --debug --target "$1" 2>&1 | tee "$log"; then
  exit 0
fi
errors="$(sed 's/\x1b\[[0-9;]*m//g' "$log" |
  grep -E -A 12 '^(error|e: )|error(\[E[0-9]+\])?:|What went wrong|FAILED' | head -c 6000)"
[ -n "$errors" ] || errors="$(tail -n 40 "$log" | head -c 6000)"
echo "::error title=APK build failed ($1)::$(printf '%s' "$errors" |
  sed -e 's/%/%25/g' | sed -e ':a;N;$!ba;s/\r//g;s/\n/%0A/g')"
exit 1
