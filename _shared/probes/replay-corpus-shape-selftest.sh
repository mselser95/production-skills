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

# MUTATION CASES: one planted change per COPY of verify-standard.sh, the copy and its lifted block live INSIDE the case's own root
# ($tmp/m-<name>), so no relative path can reach another copy. The anchor must hit exactly once; the mutant must differ from the original.
# The real gate must print EXACTLY <want-real> and the mutant EXACTLY <want-mut>; anything else (a crash, another text) is not RED.
mutated=0
mutant() { # name old new fixture-fn want-real want-mut [red]
  local md="$tmp/m-$1" r mo
  mkdir -p "$md"; n=$((n+1))
  if ! OLD="$2" NEW="$3" SRC="$probe" OUT="$md/vs.sh" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$probe" "$md/vs.sh"; then
    bad "mutation $1: anchor not found exactly once (or the mutant is identical to the original)"; return 0
  fi
  sed -n '/^go_fail_evidence() {/,/^}/p' "$md/vs.sh" >"$md/fns.sh"
  awk '/^rc_events=no; rc_ops=no/{on=1} on{print} on&&/no replay corpus -- required/{seen=1} on&&seen&&/^fi$/{exit}' "$md/vs.sh" >"$md/blk.sh"
  mkdir -p "$md/real" "$md/mut"; "$4" "$md/real"; "$4" "$md/mut"
  r=$( ( cd "$md/real" || exit 2; row() { echo "$2 $3"; }; shard_run() { return 0; }
         # shellcheck disable=SC1090
         . "$tmp/fns.sh"; PATH="$tmp/bin:$PATH"; export GO_STUB_RED="${7:-}"
         # shellcheck disable=SC1090
         . "$tmp/blk.sh" ) 2>&1 )
  mo=$( ( cd "$md/mut" || exit 2; row() { echo "$2 $3"; }; shard_run() { return 0; }
         # shellcheck disable=SC1090
         . "$md/fns.sh"; PATH="$tmp/bin:$PATH"; export GO_STUB_RED="${7:-}"
         # shellcheck disable=SC1090
         . "$md/blk.sh" ) 2>&1 )
  if [[ "$r" == "$5" && "$mo" == "$6" ]]; then mutated=$((mutated+1)); echo "MUTATION-RED: $1"
  else bad "mutation $1 not RED (real='$r' want '$5'; mutant='$mo' want '$6')"; fi
}
fx_ops() { mkdir -p "$1/regressions/2026-01-01-x"; : >"$1/regressions/2026-01-01-x/ops.json"; : >"$1/regressions/2026-01-01-x/fixture.yaml"; }
fx_ops_undriven() { fx_ops "$1"; }
fx_ops_nofixture() { mkdir -p "$1/regressions/2026-01-01-x"; : >"$1/regressions/2026-01-01-x/ops.json"; drv "$1"; }
fx_ops_driven() { fx_ops "$1"; drv "$1"; }
# 1. the "a Replay/Regression test must read ops.json" check dropped -> an ops corpus nobody drives passes
mutant undriven-check-dropped $'  rc_ops_driven=no\n' $'  rc_ops_driven=yes\n' fx_ops_undriven \
  'FAIL 1 fixtures (ops.json) but no Test*Replay*/Test*Regression* in a *_test.go reads ops.json -- the corpus is not driven by anything' \
  'PASS 1 fixtures, harness green'
# 2. the fixture.yaml requirement dropped -> a bare ops.json is a corpus
mutant fixture-yaml-not-required '[[ -f "${rc_d}fixture.yaml" && -f "${rc_d}ops.json" ]] && rc_ops=yes' '[[ -f "${rc_d}ops.json" ]] && rc_ops=yes' fx_ops_nofixture \
  'FAIL no replay corpus -- required regardless of whether event sourcing applies (the LOG is derived, the CORPUS is not)' 'PASS 1 fixtures, harness green'
# 3. a red harness ignored -> a corpus whose tests fail is called green
mutant red-harness-ignored "  elif rc_out=\$(go test ./... -run 'Replay|Regression' -count=1 2>&1); then" "  elif rc_out=\$(go test ./... -run 'Replay|Regression' -count=1 2>&1 || true); then" fx_ops_driven \
  'FAIL 1 fixtures but the harness did not run' 'PASS 1 fixtures, harness green' 1

if (( fails )); then echo "replay-corpus-shape-selftest: $fails FAIL of $n" >&2; exit 1; fi
echo "replay-corpus-shape-selftest: ok ($n cases)"
