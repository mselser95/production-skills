#!/usr/bin/env bash
# replay-corpus-shape-selftest.sh -- verifier of verify-standard.sh's `replay-corpus` row shape rule.
# provenance: derived -- guards "a corpus is a fixture dir of a DECLARED shape (events.json, or
# fixture.yaml + ops.json), non-empty, and an ops corpus is driven by a Replay/Regression test".
#
# DEFECT SHAPE. The row recognised only `regressions/*/events.json`, so the CRUD example's corpus
# (`regressions/<slug>/{ops.json,fixture.yaml}` driven through the write path) FAILed as "no corpus".
# SCENARIOS (over scratch trees, a `go` stub on PATH)
#   a  ops corpus + a TestReplay* test reading ops.json     PASS
#   b  no regressions/ dir at all                           FAIL no replay corpus
#   c  a fixture dir with neither shape (empty dir)         FAIL no replay corpus
#   d  ops corpus, no test reads ops.json                   FAIL not driven
#   e  ops.json without fixture.yaml                        FAIL no replay corpus
#   f  events.json corpus, no test file needed              PASS (unchanged behaviour)
#   g  ops corpus driven, `go test` red                     FAIL harness did not run
# PROBE_SRC=<file> points at another verify-standard.sh (mutation runs).
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
probe="${PROBE_SRC:-}"
if [[ -z "$probe" ]]; then
  for c in "${here}/verify-standard.sh" "${here}/../verify-standard.sh"; do [[ -f "$c" ]] && { probe="$c"; break; }; done
fi
[[ -f "$probe" ]] || { echo "replay-corpus-shape-selftest: FAIL -- cannot locate verify-standard.sh" >&2; exit 1; }
tmp="$(mktemp -d)" || exit 1
[[ -n "$tmp" && -d "$tmp" ]] || exit 1
trap 'rm -rf "$tmp"' EXIT
fails=0; n=0
bad() { echo "replay-corpus-shape-selftest: FAIL -- $*" >&2; fails=$((fails+1)); }

sed -n '/^go_fail_evidence() {/,/^}/p' "$probe" >"$tmp/fns.sh"
awk '/^rc_events=no; rc_ops=no/{on=1} on{print} on&&/no replay corpus -- required/{seen=1} on&&seen&&/^fi$/{exit}' "$probe" >"$tmp/blk.sh"
grep -q 'go_fail_evidence()' "$tmp/fns.sh" || { echo "replay-corpus-shape-selftest: FAIL -- go_fail_evidence not lifted" >&2; exit 1; }
[[ $(wc -l <"$tmp/blk.sh") -gt 10 ]] || { echo "replay-corpus-shape-selftest: FAIL -- replay-corpus block not found" >&2; exit 1; }
mkdir -p "$tmp/bin"
printf '#!/bin/sh\nif [ "${GO_STUB_RED:-}" = 1 ]; then echo "FAIL boom"; exit 1; fi\necho ok\nexit 0\n' >"$tmp/bin/go"
chmod +x "$tmp/bin/go"

run() { # $1 dir -> "<STATUS> <text>"
  ( cd "$1" || exit 2
    row() { echo "$2 $3"; }
    shard_run() { return 0; }
    # shellcheck disable=SC1090
    . "$tmp/fns.sh"
    PATH="$tmp/bin:$PATH"
    # shellcheck disable=SC1090
    . "$tmp/blk.sh" ) 2>&1
}
expect() { # name want-prefix want-substring dir [red]
  local out; n=$((n+1))
  out=$(GO_STUB_RED="${5:-}" run "$4")
  case "$out" in "$2 "*"$3"*) ;; *) bad "$1: want '$2 ...$3...' got '$out'";; esac
}
mk() { rm -rf "${tmp:?}/${1:?}"; mkdir -p "$tmp/$1"; }
drv() { mkdir -p "$1/internal/app"; printf 'package app_test\nfunc TestReplayCorpus(t *testing.T) { _ = "ops.json" }\n' >"$1/internal/app/replay_corpus_test.go"; }

mk a; mkdir -p "$tmp/a/regressions/2026-01-01-x"; : >"$tmp/a/regressions/2026-01-01-x/ops.json"; : >"$tmp/a/regressions/2026-01-01-x/fixture.yaml"; drv "$tmp/a"
expect "a ops corpus driven" PASS "1 fixtures" "$tmp/a"
mk b
expect "b no regressions dir" FAIL "no replay corpus" "$tmp/b"
mk c; mkdir -p "$tmp/c/regressions/2026-01-01-x"
expect "c empty fixture dir" FAIL "no replay corpus" "$tmp/c"
mk d; mkdir -p "$tmp/d/regressions/2026-01-01-x"; : >"$tmp/d/regressions/2026-01-01-x/ops.json"; : >"$tmp/d/regressions/2026-01-01-x/fixture.yaml"
expect "d ops corpus not driven" FAIL "not driven" "$tmp/d"
mk e; mkdir -p "$tmp/e/regressions/2026-01-01-x"; : >"$tmp/e/regressions/2026-01-01-x/ops.json"; drv "$tmp/e"
expect "e ops.json without fixture.yaml" FAIL "no replay corpus" "$tmp/e"
mk f; mkdir -p "$tmp/f/regressions/2026-01-01-x"; : >"$tmp/f/regressions/2026-01-01-x/events.json"
expect "f events corpus" PASS "1 fixtures" "$tmp/f"
mk g; mkdir -p "$tmp/g/regressions/2026-01-01-x"; : >"$tmp/g/regressions/2026-01-01-x/ops.json"; : >"$tmp/g/regressions/2026-01-01-x/fixture.yaml"; drv "$tmp/g"
expect "g red harness" FAIL "harness did not run" "$tmp/g" 1

if (( fails )); then echo "replay-corpus-shape-selftest: $fails FAIL of $n" >&2; exit 1; fi
echo "replay-corpus-shape-selftest: ok ($n cases)"
