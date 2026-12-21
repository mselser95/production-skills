#!/usr/bin/env bash
# prepush-summary.sh -- a selftest's summary line must be one the mutation-trend gate can count (a prepush-guard.sh check; runs alone too).
# INCIDENT x2 (2026-12-13): a newly registered selftest (secret-rules-selftest.sh, then doctor-selftest.sh) printed a summary the trend gate
# cannot parse, and `attest` failed with `NO-COUNT <suite>` on master AFTER the push. The gate reads `[0-9]+ (ok|case)` (run-once.sh count_of).
#   prepush-summary.sh output <suite>   stdin = the suite's own output: its LAST non-empty line must parse. The parser is NOT copied here:
#                                       it is `scripts/run-once.sh count`, the very function the gate uses. Exit 0 / 1 (names the format).
#   prepush-summary.sh lint [suite...]  static, runs nothing: each suite (default: every one evidence-record resolves) must carry a summary
#                                       echo of the counted shape, in itself or in a file it sources. Exit 0 / 1 / 2.
set -uo pipefail
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/.." || exit 2
FORMAT='a final line containing "<N> ok" or "<N> case" (e.g. "12 ok, 0 failed" or "60 case(s), 0 failed"); "all good" / "PASS" is not countable'
# The static shape: a number (literal, $VAR, ${VAR}, $((expr)), %d/%s, or the documented <N>/N) directly before ok|case.
SHAPE='(\$\(\([^)]*\)\)|\$[{(]?[A-Za-z_#][A-Za-z_0-9#)}]*|%[ds]|<N>|\bN\b|[0-9]+|\}) (ok|case)'
mode=${1:-}; shift || true
case "$mode" in
output)
  s=${1:-suite}
  last=$(grep -v '^[[:space:]]*$' | tail -n 1)
  if printf '%s\n' "$last" | bash scripts/run-once.sh count >/dev/null 2>&1; then exit 0; fi
  echo "prepush-summary: $s ends with: \"${last:0:120}\"" >&2
  echo "  the mutation-trend gate cannot count it (attest would fail NO-COUNT $(basename "$s")). Expected $FORMAT." >&2
  exit 1 ;;
lint)
  if (( $# )); then list=$(printf '%s\n' "$@"); else list=$(bash scripts/evidence-record.sh --list suites) || { echo "prepush-summary: evidence-record --list suites failed" >&2; exit 2; }; fi
  [[ -n "$list" ]] || { echo "prepush-summary: ZERO suites to lint" >&2; exit 2; }
  rc=0; n=0
  while IFS= read -r s; do
    [[ -n "$s" && -f "$s" ]] || continue
    n=$((n+1)); d=$(dirname "$s"); files=("$s")
    # grep exits 1 on "no include" (fine), 2+ on a real error; a partial include list would pass a suite whose summary line is in an include
    isrc=$(grep -E '^[[:space:]]*(\.|source) ' "$s"); g=$?
    if (( g > 1 )); then echo "prepush-summary: grep aborted (rc $g) reading $s" >&2; exit 2; fi
    isrc=$(printf '%s' "$isrc" | grep -oE '[A-Za-z0-9._-]+\.sh'); g=$?
    if (( g > 1 )); then echo "prepush-summary: grep aborted (rc $g) listing the includes of $s" >&2; exit 2; fi
    isrc=$(printf '%s' "$isrc" | sort -u) || { echo "prepush-summary: sort aborted listing the includes of $s" >&2; exit 2; }
    while IFS= read -r inc; do
      [[ -n "$inc" ]] || continue
      for c in "$d/$inc" "$d/lib/$inc"; do [[ -f "$c" ]] && files+=("$c"); done
    done <<<"$isrc"
    grep -Eqs "$SHAPE" "${files[@]}" || { echo "NO SUMMARY SHAPE: $s  (expected $FORMAT; the trend gate would report NO-COUNT)" >&2; rc=1; }
  done <<< "$list"
  (( rc == 0 )) && echo "prepush-summary: $n suite(s) carry a countable summary line"
  exit "$rc" ;;
*) echo "usage: prepush-summary.sh output <suite> < out | lint [suite...]" >&2; exit 2 ;;
esac
