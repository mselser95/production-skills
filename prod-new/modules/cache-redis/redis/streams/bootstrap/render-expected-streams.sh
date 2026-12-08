#!/usr/bin/env bash
# render-expected-streams.sh - the expression of alert StreamsStreamAbsent, rendered from
# observability/expected-streams.txt (one `q:<name>` per line, # comments). Usage:
#   render-expected-streams.sh --print   the expression on stdout (what scripts/cache-check.sh compares)
#   render-expected-streams.sh --write   rewrite the `expr:` line after the marker in the rules file
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
list="$root/observability/expected-streams.txt"
rules="${RULES_FILE:-$root/../observability/alerts/streams.rules.yml}"
marker='# expected-streams: rendered'
terms=""; seen=" "
while IFS= read -r l; do
  l="${l%%#*}"; l="${l//[[:space:]]/}"
  [ -n "$l" ] || continue
  case "$l" in q:*) ;; *) echo "render-expected-streams: '$l' is not a work stream (q:<name>)" >&2; exit 1;; esac
  case "$l" in *[!A-Za-z0-9_.:-]*) echo "render-expected-streams: '$l' has characters outside [A-Za-z0-9_.:-]" >&2; exit 1;; esac
  case "$seen" in *" $l "*) echo "render-expected-streams: '$l' is listed twice" >&2; exit 1;; esac
  seen="$seen$l "
  terms="${terms:+$terms or }label_replace(vector(1), \"stream\", \"$l\", \"\", \"\")"
done < "$list"
[ -n "$terms" ] || { echo "render-expected-streams: expected-streams.txt names no stream" >&2; exit 1; }
expr="($terms) unless on (stream) redis_stream_length{stream=~\"q:.*\"}"
case "${1:-}" in
  --print) printf '%s\n' "$expr";;
  --write)
    n="$(grep -c -F "$marker" "$rules")"; [ "$n" = 1 ] || { echo "render-expected-streams: want exactly one marker in $rules, found $n" >&2; exit 1; }
    awk -v m="$marker" -v e="        expr: $expr" 'f { print e; f=0; next } { print } index($0, m) { f=1 }' "$rules" > "$rules.new" && mv "$rules.new" "$rules";;
  *) echo "usage: render-expected-streams.sh --print|--write" >&2; exit 2;;
esac
