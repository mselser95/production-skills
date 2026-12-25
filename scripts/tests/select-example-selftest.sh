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
  # build, vet and test are independent reads of the same tree (the shared GOCACHE locks itself): run them at once,
  # check every rc, print in the fixed order build, vet, test. Same three steps, same case names.
  local n=0 sd="$tmp/step.$kind"; mkdir -p "$sd"
  for step in "go build ./..." "go vet ./..." "go test ./..."; do
    n=$((n + 1)); ( cd "$d" && $step >"$sd/$n.out" 2>&1; echo $? >"$sd/$n.rc" ) &
  done
  wait
  n=0
  for step in "go build ./..." "go vet ./..." "go test ./..."; do
    n=$((n + 1)); rc=$(cat "$sd/$n.rc" 2>/dev/null || echo 255); o=$(cat "$sd/$n.out" 2>/dev/null)
    if [ "$rc" = 0 ]; then _ok "$kind: $step"
    else _fail "$kind: $step rc=$rc: $(printf '%s' "$o" | grep -v '^ok\|no test files' | head -n 3 | tr '\n' '|' | cut -c1-240)"; fi
  done
}
# ---- mutation cases (p759): select-example.sh's two refusals, proven on a TINY prod-new (no go build/vet/test) -----------------
# The tiny tree holds only the removal-set paths (read from the script under test, so it cannot rot), so `select-example.sh crud`
# reaches `go get` in a dir with no go.mod and dies there in well under a second. The REAL script on the full tiny tree must die at
# "go get pgx" (it got PAST the removal loop); on a tree missing the last entry it must die at "removal-set entry matches nothing".
# Each mutant is written by mut_make (anchor exactly once, parses, not equivalent) in its own scratch-directory root, and asserted to produce
# the EXACT degraded outcome (rc and text) -- a crash or a syntax error is not a catch. SELECT_EXAMPLE_MUT_ONLY=1 runs only this block.
# shellcheck source=lib/mutant.sh
. "$repo/scripts/tests/lib/mutant.sh"
MUT_STATE="$tmp/mutstate"; mkdir -p "$MUT_STATE"; mut_init
mini_tree() { # mini_tree <root> <script> <omit-last:0|1>: scripts/ + template/ (removal-set paths only) + template-crud/
  local root="$1" script="$2" omit="$3" e list
  mkdir -p "$root/scripts" "$root/template" "$root/template-crud"
  cp "$script" "$root/scripts/select-example.sh"; : >"$root/template-crud/overlay.txt"
  list=$(awk "/^REMOVAL_SET='/{on=1;next} on&&/^'/{exit} on&&NF{print}" "$pn/scripts/select-example.sh" | tr '*' 'x')
  [ "$omit" = 1 ] && list=$(printf '%s\n' "$list" | sed '$d')
  for e in $list; do mkdir -p "$root/template/$(dirname "$e")"; : >"$root/template/$e"; done
}
mini_run() { # mini_run <root> <kind> [dest-prefill]: run the tree's select-example.sh offline, no go module proxy
  local root="$1" kind="$2" dest="$1/dest"
  mkdir -p "$dest"; [ -n "${3:-}" ] && : >"$dest/$3"
  GOFLAGS="" GOPROXY=off GOCACHE="$tmp/gocache" CGO_ENABLED=0 bash "$root/scripts/select-example.sh" "$kind" "$dest"
}
mutcase() { # mutcase <name> <anchor> <replacement> <omit> <kind> <prefill> <want-rc> <want-text>
  local name="$1" root out
  root=$(mktemp -d "$tmp/mut.XXXXXX") || return 1
  mkdir -p "$root/src"
  if ! mut_make "$pn/scripts/select-example.sh" "$root/src/select-example.sh" "$2" "$3"; then
    printf '  FAIL mutation %s: the mutant was refused\n' "$name"; FAILED=$((FAILED + 1)); CASES=$((CASES + 1)); return
  fi
  mini_tree "$root/m" "$root/src/select-example.sh" "$4"
  out=$(mut_expect "$name" "$7" "$8" -- mini_run "$root/m" "$5" "$6" 2>&1); CASES=$((CASES + 1))
  case "$out" in "MUTATION-RED: $name") printf '%s\n' "$out" ;; *) printf '  FAIL mutation %s: %s\n' "$name" "$out"; FAILED=$((FAILED + 1)) ;; esac
}
mutcontrol() { # mutcontrol <label> <omit> <prefill> <want-rc> <want-text>: the REAL script, so a mutant is compared with a known outcome
  local root out rc
  root=$(mktemp -d "$tmp/mut.XXXXXX") || return 1
  mini_tree "$root/m" "$pn/scripts/select-example.sh" "$2"
  out=$(mini_run "$root/m" crud "$3" 2>&1); rc=$?; CASES=$((CASES + 1))
  if [ "$rc" = "$4" ] && case "$out" in *"$5"*) true ;; *) false ;; esac; then printf '  ok   control %s: rc=%s %s\n' "$1" "$rc" "$5"
  else printf '  FAIL control %s: want rc=%s %s; got rc=%s: %s\n' "$1" "$4" "$5" "$rc" "$(printf '%s' "$out" | head -c 200)"; FAILED=$((FAILED + 1)); fi
}
mutblock() {
mutcontrol "full tree reaches go get" 0 "" 1 "go get pgx v5.13.0 failed"
mutcontrol "dangling entry is refused" 1 "" 1 "removal-set entry matches nothing"
mutcontrol "non-empty dest is refused" 0 keep.txt 1 "exists and is not empty"
mutcase "select-example: dangling-entry check neutered" '[ "$matched" = 1 ] || die "removal-set entry matches nothing: $pat"' \
  '[ "$matched" = 1 ] || true' 1 crud "" 1 "go get pgx v5.13.0 failed"
mutcase "select-example: matched flag never set" 'matched=1
      rm -rf "$p"' 'matched=0
      rm -rf "$p"' 0 crud "" 1 "removal-set entry matches nothing"
mutcase "select-example: non-empty dest accepted" 'die "dest '"'"'$dest'"'"' exists and is not empty"' 'true' 0 events keep.txt 0 "select-example: events ->"
}
if [ -n "${SELECT_EXAMPLE_MUT_ONLY:-}" ]; then mutblock; echo "select-example: $CASES cases, $FAILED failed"; [ "$FAILED" = 0 ]; exit; fi

# The mutation block (offline, a few seconds) runs beside the two legs instead of before them; its lines are
# printed first, as before, and counted from the log (CASES/FAILED live in the subshell).
mkdir -p "$tmp/log"
mutblock >"$tmp/log/mut.txt" 2>&1 &
for kind in events crud; do leg "$kind" >"$tmp/log/$kind.txt" 2>&1 & done
wait
for kind in mut events crud; do
  cat "$tmp/log/$kind.txt"
  CASES=$((CASES + $(grep -c -e '^  ok   ' -e '^  FAIL [^\[]' -e '^MUTATION-RED: ' "$tmp/log/$kind.txt")))
  FAILED=$((FAILED + $(grep -c '^  FAIL [^\[]' "$tmp/log/$kind.txt")))
done

echo "select-example: $CASES cases, $FAILED failed"
[ "$FAILED" = 0 ]
