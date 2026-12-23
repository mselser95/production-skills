#!/usr/bin/env bash
# fuzz-row-selftest.sh -- the verifier of verify-standard.sh's `fuzz` row.
#
# THE DEFECT SHAPE. Targets are discovered by grepping `func Fuzz*` in
# *_test.go, which ignores build tags, comments and strings, and the old row
# treated exit 0 as "ran clean". `go test -fuzz ^F$` on a target the lane never
# compiles prints "testing: warning: no fuzz tests to fuzz" and exits 0 -- a
# pass without the work. Also, two packages declaring the same target name were
# resolved to the first file only.
#
# SCENARIOS (count derived at run time):
#   A  one real target                       PASS, evidence names it as fuzzed
#   B  the same name in two packages         both fuzzed (2), not one
#   C  a build-tagged target beside a real one   PASS but the row NAMES the
#                                            tag-gated target as not fuzzed
#   D  only a build-tagged target            FAIL (nothing fuzzed in this lane)
#   E  a target present only in a comment    FAIL naming it (not listed by go)
#   F  go exits 0 without `fuzz: elapsed`    FAIL (never fuzzed)
#   G  targets under a hidden dir, a nested module, vendor/, testdata/
#                                            not this module's: PASS over the one real target
#
# It lifts the probe's real fuzz block by anchor (start AND end must be seen).
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
probe=""
for c in "${here}/verify-standard.sh" "${here}/../verify-standard.sh"; do [[ -f "$c" ]] && { probe="$c"; break; }; done
[[ -n "$probe" ]] || { echo "fuzz-row-selftest: FAIL -- cannot locate verify-standard.sh" >&2; exit 1; }
REAL_GO="$(command -v go)" || { echo "fuzz-row-selftest: FAIL -- go is required" >&2; exit 1; }
export REAL_GO

block="$(awk '/^fuzz_test_files\(\) \{/{on=1} on{print} on && /^else row "fuzz" FAIL "no fuzz targets"; fi$/{seen=1; exit} END{exit seen ? 0 : 1}' "$probe")" || {
  echo "fuzz-row-selftest: FAIL -- the fuzz block's start or end anchor is gone from $probe" >&2; exit 1; }
# The probe gates this block to its `fuzzbench` shard group; the region's
# opening line falls inside the lifted span and its closing `fi` just after it.
# Drop the marker line so the lifted block is the row logic alone (exactly what
# a full or fuzzbench run executes).
block="$(grep -vE '^if shard_run [a-z]+; then[[:space:]]+# @shard-begin [a-z]+[[:space:]]*$' <<<"$block")"
grep -q 'fuzz: elapsed' <<<"$block" || { echo "fuzz-row-selftest: FAIL -- lifted block carries no elapsed check; anchor moved" >&2; exit 1; }

work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
mkdir -p "$work/shim"
cat > "$work/shim/go" <<'SH'
#!/usr/bin/env bash
if [[ "${GO_SHIM_NO_ELAPSED:-}" == 1 && " $* " == *" -fuzz="* ]]; then
  o=$("$REAL_GO" "$@" 2>&1); rc=$?
  grep -v 'fuzz: elapsed' <<<"$o"; exit "$rc"
fi
exec "$REAL_GO" "$@"
SH
chmod +x "$work/shim/go"

failures=0; CASES=0; SCEN=0; ROW=""
scenario() { SCEN=$((SCEN+1)); echo "$1"; }
# The eval runs in a subshell, so `row` writes to a file the parent reads back.
row() { printf '%s|%s|%s\n' "$1" "$2" "$3" > "$ROWFILE"; }
fz() { printf 'package %s\n\nimport "testing"\n\nfunc %s(f *testing.F) {\n\tf.Add(1)\n\tf.Fuzz(func(t *testing.T, n int) { _ = n })\n}\n' "$1" "$2"; }
# mk <dir> then files are added by the caller
mk() { mkdir -p "$1"; printf 'module example.com/fz\n\ngo 1.22\n' > "$1/go.mod"; }
run() { # run <dir> [no-elapsed]
  export ROWFILE="$1/row.txt"; : > "$ROWFILE"
  ( cd "$1" && export PATH="$work/shim:$PATH" GO_SHIM_NO_ELAPSED="${2:-0}" && eval "$block" ) >"$1/out.txt" 2>&1
  ROW=$(<"$ROWFILE")
}
expect() { # expect <label> <verdict> [substring]
  if [[ "${ROW#*|}" != "$2|"* ]]; then echo "  FAIL $1: row is '${ROW:-<none>}', want $2" >&2; failures=$((failures+1)); return; fi
  if [[ -n "${3:-}" ]] && ! grep -qF -- "$3" <<<"$ROW"; then echo "  FAIL $1: evidence lacks '$3' (got: $ROW)" >&2; failures=$((failures+1)); return; fi
  CASES=$((CASES+1)); echo "  ok   $1"
}

scenario "A. one real target"
d="$work/a"; mk "$d"; mkdir "$d/a"; fz a FuzzA > "$d/a/a_test.go"; run "$d"
expect "A PASS, fuzzed" PASS "1 target(s)"

scenario "B. the same target name in two packages -> both fuzzed"
d="$work/b"; mk "$d"; mkdir "$d/a" "$d/b"; fz a FuzzX > "$d/a/a_test.go"; fz b FuzzX > "$d/b/b_test.go"; run "$d"
expect "B two (package,name) pairs fuzzed" PASS "2 target(s)"

scenario "C. a build-tagged target beside a real one -> PASS, but the row names it"
d="$work/c"; mk "$d"; mkdir "$d/a" "$d/c"; fz a FuzzA > "$d/a/a_test.go"
{ printf '//go:build candidate\n\n'; fz c FuzzC; } > "$d/c/c_test.go"; run "$d"
expect "C PASS" PASS "1 target(s)"
expect "C names the tag-gated target" PASS "tag-gated, NOT fuzzed"

scenario "D. only a build-tagged target -> FAIL, nothing fuzzed"
d="$work/d"; mk "$d"; mkdir "$d/c"; { printf '//go:build candidate\n\n'; fz c FuzzC; } > "$d/c/c_test.go"; run "$d"
expect "D FAIL" FAIL "none fuzzed"

scenario "E. a target that exists only in a comment -> FAIL naming it"
d="$work/e"; mk "$d"; mkdir "$d/a"; fz a FuzzA > "$d/a/a_test.go"
printf '// func FuzzGone(f *testing.F) was deleted\n' >> "$d/a/a_test.go"; run "$d"
expect "E FAIL names FuzzGone" FAIL "FuzzGone"

scenario "G. targets in a hidden dir (agent worktree), a nested module, vendor/ and testdata/ are not this module's"
d="$work/g"; mk "$d"; mkdir -p "$d/a" "$d/.claude/worktrees/w/x" "$d/sub/y" "$d/vendor/v" "$d/a/testdata/t"
fz a FuzzA > "$d/a/a_test.go"
mk "$d/.claude/worktrees/w"; fz x FuzzHidden > "$d/.claude/worktrees/w/x/x_test.go"
mk "$d/sub"; fz y FuzzNested > "$d/sub/y/y_test.go"
fz v FuzzVendored > "$d/vendor/v/v_test.go"
fz t FuzzTestdata > "$d/a/testdata/t/t_test.go"
run "$d"
expect "G PASS over the root module's one target" PASS "1 target(s)"

scenario "F. go exits 0 but prints no 'fuzz: elapsed' -> FAIL"
d="$work/f"; mk "$d"; mkdir "$d/a"; fz a FuzzA > "$d/a/a_test.go"; run "$d" 1
expect "F FAIL" FAIL "never ran a fuzz iteration"

# MUTATION CASES: one planted change in a copy of the lifted block; the scenario that guards the rule must go RED (its expectation no
# longer holds on the mutant). A mutation whose anchor is not found exactly once FAILS loudly.
block_real="$block"
mutate_block() { # old new -> sets $block to the mutated copy of the real block; returns 1 (counted FAIL) when the anchor misses
  local m
  m="$(OLD="$1" NEW="$2" BLK="$block_real" python3 -I -c '
import os,sys
b=os.environ["BLK"]; o=os.environ["OLD"]
if b.count(o)!=1: sys.exit(3)
sys.stdout.write(b.replace(o,os.environ["NEW"]))')" || { echo "  FAIL mutation anchor not found exactly once: $1" >&2; failures=$((failures+1)); block="$block_real"; return 1; }
  [[ "$m" != "$block_real" ]] || { echo "  FAIL mutation left the block identical: $1" >&2; failures=$((failures+1)); return 1; }
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  bash -n <<<"$m" 2>/dev/null || { echo "  FAIL mutation does not parse (a syntax error is not a catch): $1" >&2; failures=$((failures+1)); block="$block_real"; return 1; }
  block="${m//-fuzztime=3s/-fuzztime=1s}"   # a 1 s fuzz keeps the mutant scenarios cheap; the rule under mutation is unaffected
}
expect_red() { # expect_red <label> <real-verdict> <real-substring> <mutant-verdict> <mutant-substring> : the mutant must print ITS OWN weakened verdict; a crash or a blank row proves nothing
  if [[ "${ROW#*|}" != "$4|"* ]] || ! grep -qF -- "$5" <<<"$ROW"; then
    echo "  FAIL mutation '$1' not the weakened verdict: want $4 with '$5', row is '${ROW:-<none>}'" >&2; failures=$((failures+1)); return
  fi
  if [[ "${ROW#*|}" == "$2|"* ]] && grep -qF -- "$3" <<<"$ROW"; then
    echo "  FAIL mutation '$1' is not RED: the mutant still satisfies the fixture (row: $ROW)" >&2; failures=$((failures+1)); return
  fi
  CASES=$((CASES+1)); echo "  ok   mutation RED: $1"; echo "MUTATION-RED: $1"
}
scenario "M1. mutation: the 'fuzz: elapsed' requirement dropped -> scenario F must go RED"
if mutate_block " || ! grep -q 'fuzz: elapsed' <<<\"\$fout\"" ""; then
  d="$work/m1"; mk "$d"; mkdir "$d/a"; fz a FuzzA > "$d/a/a_test.go"; run "$d" 1
  expect_red "elapsed check removed: F still FAILs" FAIL "never ran a fuzz iteration" PASS "1 target(s)"
fi
scenario "M2. mutation: pairs collapsed to the first package (the old head -1 defect) -> scenario B must go RED"
if mutate_block "xargs -n1 dirname 2>/dev/null | sort -u)" "xargs -n1 dirname 2>/dev/null | sort -u | head -1)"; then
  d="$work/m2"; mk "$d"; mkdir "$d/a" "$d/b"; fz a FuzzX > "$d/a/a_test.go"; fz b FuzzX > "$d/b/b_test.go"; run "$d"
  expect_red "first-package-only: B still fuzzes both" PASS "2 target(s)" PASS "1 target(s)"
fi
scenario "M3. mutation: the toolchain-listing gate skipped -> scenario E must go RED"
if mutate_block 'if ! grep -qx "$f" <<<"$listed"; then' 'if false; then'; then
  d="$work/m3"; mk "$d"; mkdir "$d/a"; fz a FuzzA > "$d/a/a_test.go"
  printf '// func FuzzGone(f *testing.F) was deleted\n' >> "$d/a/a_test.go"; run "$d"
  expect_red "listing gate skipped: E still names FuzzGone" FAIL "FuzzGone" FAIL "1 of 2 target(s) failed"
fi
scenario "M4. mutation: nested-module exclusion skipped -> scenario G must go RED"
if mutate_block '[[ "$tf" == "$nm"/* ]] && continue 2' ':'; then
  d="$work/m4"; mk "$d"; mkdir -p "$d/a" "$d/sub/y"; fz a FuzzA > "$d/a/a_test.go"
  mk "$d/sub"; fz y FuzzNested > "$d/sub/y/y_test.go"; run "$d"
  expect_red "nested module counted: G still sees one target" PASS "1 target(s)" FAIL "FuzzNested"
fi
block="$block_real"

if [[ "$failures" -ne 0 ]]; then echo "fuzz-row-selftest: FAIL -- ${failures} assertion(s) failed" >&2; exit 1; fi
echo "fuzz-row-selftest: PASS -- ${CASES} case(s) over ${SCEN} scenarios against the probe's real fuzz block"
