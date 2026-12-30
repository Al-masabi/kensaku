#!/usr/bin/env bash
# Runs `cargo test` with the given arguments (or `cargo clippy` when the first one
# is "clippy") and, on failure, repeats the errors as an annotation, which is
# readable without downloading the job log.
set -uo pipefail
log="$(mktemp)"
command=test
[ "${1:-}" = clippy ] && { command=clippy; shift; }
cargo $command "$@" 2>&1 | tee "$log" && exit 0
errors="$(grep -E -A 12 "^error|panicked at|^failures:" "$log" | head -c 6000)"
[ -n "$errors" ] || errors="$(tail -n 40 "$log" | head -c 6000)"
echo "::error title=cargo $command failed::$(printf '%s' "$errors" |
  sed -e 's/%/%25/g' | sed -e ':a;N;$!ba;s/\r//g;s/\n/%0A/g')"
exit 1
