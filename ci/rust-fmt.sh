#!/usr/bin/env bash
# `cargo fmt --check` for one manifest, with the diff repeated as an annotation
# so a formatting failure is readable without downloading the job log.
set -uo pipefail
manifest="${1:?usage: rust-fmt.sh <manifest-path>}"
log="$(mktemp)"
if cargo fmt --manifest-path "$manifest" --all -- --check > "$log" 2>&1; then
  cat "$log"
  exit 0
fi
cat "$log"
diff="$(grep -E '^(Diff in|[-+][^-+]|@@|  *->)' "$log" | head -c 6000)"
[ -n "$diff" ] || diff="$(head -c 6000 "$log")"
echo "::error title=cargo fmt failed ($manifest)::$(printf '%s' "$diff" |
  sed -e 's/%/%25/g' | sed -e ':a;N;$!ba;s/\r//g;s/\n/%0A/g')"
exit 1
