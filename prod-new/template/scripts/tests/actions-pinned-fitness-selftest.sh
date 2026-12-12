#!/usr/bin/env bash
# actions-pinned-fitness-selftest.sh -- prove scripts/actions-pinned-fitness.sh
# can FAIL: drives the real script against crafted workflows, both directions.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
gate="$here/actions-pinned-fitness.sh"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
sha=0123456789abcdef0123456789abcdef01234567
fails=0

# run <name> <expect:0|1> <uses-line>
run() {
  local name=$1 want=$2 line=$3 d="$tmp/$1"
  mkdir -p "$d"
  printf 'jobs:\n  a:\n    steps:\n      %s\n' "$line" > "$d/w.yaml"
  local rc=0
  bash "$gate" "$d" >/dev/null 2>&1 || rc=$?
  if [[ "$rc" -ne "$want" ]]; then
    printf 'FAIL  %s: want rc=%s got rc=%s\n' "$name" "$want" "$rc" >&2; fails=$((fails+1))
  else
    printf 'ok    %s\n' "$name"
  fi
}
run sha-ok        0 "- uses: actions/checkout@${sha} # v4.4.0"
run sha-path-ok   0 "- uses: actions/cache/restore@${sha} # v4"
run local-ok      0 "- uses: ./.github/actions/x"
run docker-ok     0 "- uses: docker://alpine@sha256:$(printf 'a%.0s' $(seq 64))"
run tag-red       1 "- uses: actions/checkout@v4"
run branch-red    1 "- uses: actions/checkout@main"
run hex39-red     1 "- uses: actions/checkout@${sha%?} # v4"
run hex41-red     1 "- uses: actions/checkout@${sha}0 # v4"
run upper-red     1 "- uses: actions/checkout@$(printf '%s' "$sha" | tr a-f A-F)"
run nover-red     1 "- uses: actions/checkout"
run dockertag-red 1 "- uses: docker://alpine:3.20"
run keyed-red     1 "uses: actions/setup-go@v5"

mkdir -p "$tmp/empty"
if bash "$gate" "$tmp/empty" >/dev/null 2>&1; then printf 'FAIL  zero-files green\n' >&2; fails=$((fails+1)); else printf 'ok    zero-files red\n'; fi
mkdir -p "$tmp/nouses"; printf 'on: push\n' > "$tmp/nouses/w.yaml"
if bash "$gate" "$tmp/nouses" >/dev/null 2>&1; then printf 'FAIL  zero-uses green\n' >&2; fails=$((fails+1)); else printf 'ok    zero-uses red\n'; fi

[[ "$fails" -eq 0 ]] || { printf 'actions-pinned-fitness-selftest: %d FAIL\n' "$fails" >&2; exit 1; }
echo "actions-pinned-fitness-selftest: all cases behaved"
