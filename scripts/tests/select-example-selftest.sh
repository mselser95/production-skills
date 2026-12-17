#!/usr/bin/env bash
# select-example-selftest.sh -- BOTH example domains the prod-new scaffold can be born with
# (`select-example.sh events|crud`) must yield a tree that BUILDS, VETS and passes its unit tests
# once the placeholders are substituted the way prod-new/SKILL.md instructs.
#
# WHY. The crud tree is the template minus a removal set plus an overlay; nothing built it, so a
# template file the removal set misses (or a type the overlay duplicates, e.g. two `SpanFunc`)
# would ship a scaffold that does not compile, discovered by the first user. This builds it.
# Covered: select-example.sh for events and crud (its own removal-set check FAILs a dangling
# entry, rc asserted), `events` diff -r identical to the template, placeholders substituted in
# contents AND the cmd/<SERVICE> path, no slot left, then `go build ./... && go vet ./... &&
# go test ./...` (unit tier only: tagged integration/e2e tiers, docker and the verify-standard
# gate are NOT run here). The crud leg needs the Go module proxy once (pgx pin).
#
# SELECT_EXAMPLE_PRODNEW=<dir> points at a (mutant) copy of prod-new/ for the mutation harness.
# provenance: candidate
# ttl: 2027-01-20
# Usage: bash scripts/tests/select-example-selftest.sh
# Exit:  0 all cases behaved; 1 a case failed; 2 cannot run.
set -uo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
pn="${SELECT_EXAMPLE_PRODNEW:-$repo/prod-new}"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/select-example.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
command -v go >/dev/null && command -v diff >/dev/null || { echo "select-example: go and diff are required"; exit 2; }
export GOCACHE="${GOCACHE:-$tmp/gocache}"
export CGO_ENABLED=0 # pure-Go build: the suite needs no C toolchain (cc1/gcc/ld/as)

CASES=0; FAILED=0

# substitute <dir>: SKILL.md's rule -- contents of every text file AND the cmd/<SERVICE> path.
substitute() {
  ( cd "$1" || exit 1
    grep -rlI -e '<OWNER>' -e '<SERVICE>' . | while IFS= read -r f; do
      sed -e 's#<OWNER>#acme#g' -e 's#<SERVICE>#svc#g' "$f" >"$f.sub" && mv "$f.sub" "$f" || exit 1
    done
    [ -d 'cmd/<SERVICE>' ] && mv 'cmd/<SERVICE>' cmd/svc
    exit 0 )
}

# The two legs share nothing (own dir, own log), so they run as a bounded pool of two and their lines are
# printed in the fixed order events, crud; the case names, their order and the counts are unchanged.
leg() {
  local kind="$1" d="$tmp/$1" out rc left step o
  _ok()   { printf '  ok   %s\n' "$1"; }
  _fail() { printf '  FAIL %s\n' "$1"; }
  out=$(bash "$pn/scripts/select-example.sh" "$kind" "$d" 2>&1); rc=$?
  if [ "$rc" != 0 ]; then _fail "$kind: select-example.sh rc=$rc: $(printf '%s' "$out" | tail -n 2 | tr '\n' '|' | cut -c1-200)"; return; fi
  _ok "$kind: select-example.sh succeeds (every removal-set entry matched)"
  if [ "$kind" = events ]; then
    if diff -r "$pn/template" "$d" >/dev/null 2>&1; then _ok "events: byte-identical to the template"
    else _fail "events: differs from the template"; fi
  fi
  if ! substitute "$d"; then _fail "$kind: substitution failed"; return; fi
  left=$(grep -rlI -e '<OWNER>' -e '<SERVICE>' "$d" 2>/dev/null | head -n 3 | tr '\n' ' ')
  [ -z "$left" ] && [ -z "$(find "$d" -name '*<*>*' | head -n 1)" ] && _ok "$kind: no slot left in contents or paths" || _fail "$kind: slots left: $left"
  for step in "go build ./..." "go vet ./..." "go test ./..."; do
    o=$(cd "$d" && $step 2>&1); rc=$?
    if [ "$rc" = 0 ]; then _ok "$kind: $step"
    else _fail "$kind: $step rc=$rc: $(printf '%s' "$o" | grep -v '^ok\|no test files' | head -n 3 | tr '\n' '|' | cut -c1-240)"; fi
  done
}
mkdir -p "$tmp/log"
for kind in events crud; do leg "$kind" >"$tmp/log/$kind.txt" 2>&1 & done
wait
for kind in events crud; do
  cat "$tmp/log/$kind.txt"
  CASES=$((CASES + $(grep -c -e '^  ok   ' -e '^  FAIL ' "$tmp/log/$kind.txt")))
  FAILED=$((FAILED + $(grep -c '^  FAIL ' "$tmp/log/$kind.txt")))
done

echo "select-example: $CASES cases, $FAILED failed"
[ "$FAILED" = 0 ]
