#!/usr/bin/env bash
# mutation-baseline-selftest.sh -- scripts/mutation-baseline.sh check mode must fail when the
# recorded **total** line differs from the sum of the recorded rows (it used to compare rows only).
# provenance: candidate
# ttl: 2027-01-20
# Drives the script through its MUTATION_BASELINE_FILE / MUTATION_BASELINE_SUITES overrides with a
# tiny fake suite, so it does not re-run the repo's selftests.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MB="${MB_SCRIPT:-$root/scripts/mutation-baseline.sh}"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/mutation-baseline-selftest.XXXXXX") || exit 2
trap 'rm -rf "$TMP"' EXIT
# SMALL SCRATCH ROOT. Both scripts under test `cd` to their own parent directory and run-once.sh computes a tree identity
# (`git rev-parse` + `git status` over the whole work tree) on EVERY call; the cases below make ~200 such calls, so against the real
# checkout (thousands of tracked files, far slower over a bind mount) the suite cost minutes. The REAL scripts are copied here at
# run time from the tree under test (MB_SCRIPT still overrides the baseline script) into a throwaway one-commit git repo, so `git status` walks a
# handful of files and nothing can drift: no case reads any other file of the real repository.
SR="$TMP/sroot"; mkdir -p "$SR/scripts"
cp "$root/scripts/run-once.sh" "$SR/scripts/run-once.sh" || exit 2
cp "$MB" "$SR/scripts/mutation-baseline.sh" || exit 2
if ! { git -C "$SR" init -q && git -C "$SR" add -A && git -C "$SR" -c user.email=selftest@example.invalid -c user.name=selftest -c commit.gpgsign=false commit -q -m scratch; } >/dev/null 2>&1; then
  echo "mutation-baseline selftest: cannot build the scratch git root" >&2; exit 2
fi
MB="$SR/scripts/mutation-baseline.sh"
printf '#!/usr/bin/env bash\necho "fake selftest: 3 case(s) passed"\n' > "$TMP/a-selftest.sh"
printf '#!/usr/bin/env bash\necho "fake selftest: 4 case(s) passed"\n' > "$TMP/b-selftest.sh"
export MUTATION_BASELINE_SELFTEST=1
export MUTATION_BASELINE_SUITES="$TMP/a-selftest.sh $TMP/b-selftest.sh" MUTATION_BASELINE_FILE="$TMP/base.md"

CASES=0; FAILED=0
check() { CASES=$((CASES+1)); if [ "$2" = "$3" ]; then printf '  ok   %-62s %s\n' "$1" "$3"
  else printf '  FAIL %-62s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED+1)); fi; }
# Check mode never runs a suite: it reads counts from a recorded pass. So `run` first records a real run of every fake suite
# (scripts/run-once.sh, run id mbseed) and hands that results file to the gate; --write still executes, as it always did.
RO="$SR/scripts/run-once.sh"; SEEDEV="$TMP/seed.tsv"
seedall() { local t; rm -f "$SEEDEV"; for t in $MUTATION_BASELINE_SUITES; do EVIDENCE_RESULTS="$SEEDEV" EVIDENCE_RUN_ID=mbseed bash "$RO" --quiet --count "selftest:$t" -- bash "$t" >/dev/null 2>&1; done; }
run() { seedall; EVIDENCE_RESULTS="$SEEDEV" EVIDENCE_RUN_ID=mbseed bash "$MB" "$@" >"$TMP/out" 2>&1; echo $?; }

check "--write records a baseline" 0 "$(run --write)"
check "check mode on a fresh baseline passes" 0 "$(run)"
check "no stored total row is written (derived, merge-conflict-free)" 0 "$(grep -cE '^\| \*\*total\*\*' "$TMP/base.md")"

# A stored total is no longer written, so each NEG case below reintroduces one (stale) on purpose.
cp "$TMP/base.md" "$TMP/good.md"; printf '| **total** | **7** |\n' >> "$TMP/good.md"
sed 's/^| \*\*total\*\* | \*\*7\*\* |/| **total** | **9** |/' "$TMP/good.md" > "$TMP/base.md"
check "NEG: total inflated above the row sum -> FAIL" 1 "$(run)"
grep -q 'recorded \*\*total\*\* (9) != sum' "$TMP/out" && r=named || r=unnamed
check "NEG: the failure names total vs sum" named "$r"
sed 's/^| \*\*total\*\* | \*\*7\*\* |/| **total** | **5** |/' "$TMP/good.md" > "$TMP/base.md"
check "NEG: total deflated below the row sum -> FAIL" 1 "$(run)"
grep -v '^| \*\*total\*\*' "$TMP/good.md" > "$TMP/base.md"
check "absent stored total line -> PASS (total is derived)" 0 "$(run)"
sed 's/^| `a-selftest.sh` | 3 |/| `a-selftest.sh` | 30 |/' "$TMP/good.md" | grep -v '^| \*\*total\*\*' > "$TMP/base.md"
check "a wrong row (a: 30 recorded, 3 measured) FELL -> FAIL with no stored total" 1 "$(run)"
sed -e 's/^| `a-selftest.sh` | 3 |/| `a-selftest.sh` | 5 |/' -e 's/^| \*\*total\*\* | \*\*7\*\* |/| **total** | **9** |/' "$TMP/good.md" > "$TMP/base.md"
check "a consistent baseline whose row FELL still FAILs (existing gate kept)" 1 "$(run)"

# ---- staleness: a row more than 4 below the measured count WARNS (exit unchanged); a fall still FAILS ----
# provenance: candidate; ttl: 2027-06-30; pinning: true
printf '#!/usr/bin/env bash\necho "fake selftest: 20 case(s) passed"\n' > "$TMP/f-selftest.sh"
SAVE_SUITES="$MUTATION_BASELINE_SUITES"; MUTATION_BASELINE_SUITES="$TMP/f-selftest.sh"; export MUTATION_BASELINE_SUITES
check "stale: --write records the fake suite" 0 "$(run --write)"
cp "$TMP/base.md" "$TMP/fgood.md"
check "stale: a fresh row does not warn" 0 "$(run >/dev/null; grep -c STALE "$TMP/out")"
sed 's/^| `f-selftest.sh` | 20 |/| `f-selftest.sh` | 16 |/; s/\*\*20\*\*/**16**/; s/| 20 |$/| 16 |/' "$TMP/fgood.md" > "$TMP/base.md"
check "stale: a row 4 below is within the slack -> no warning" 0 "$(run >/dev/null; grep -c STALE "$TMP/out")"
sed 's/^| `f-selftest.sh` | 20 |/| `f-selftest.sh` | 15 |/; s/\*\*20\*\*/**15**/' "$TMP/fgood.md" > "$TMP/base.md"
rc=$(run); check "stale: a row 5 below -> exit stays 0 (warning only)" 0 "$rc"
check "stale: a row 5 below -> STALE line names the suite" 1 "$(grep -c 'STALE .*f-selftest.sh  recorded 15, measured 20' "$TMP/out")"
check "stale: a row 5 below -> WARNING summary printed" 1 "$(grep -c 'WARNING 1 row(s) more than 4' "$TMP/out")"
# tolerance: more than 5 cases AND more than 10 % below FAILS (STALE-FAIL); within it only warns
sed 's/^| `f-selftest.sh` | 20 |/| `f-selftest.sh` | 14 |/; s/\*\*20\*\*/**14**/' "$TMP/fgood.md" > "$TMP/base.md"
check "stale: a row 6 below (>5 and >10%) -> FAIL" 1 "$(run)"
check "stale: ...and STALE-FAIL names the suite" 1 "$(grep -c 'STALE-FAIL .*f-selftest.sh  recorded 14, measured 20' "$TMP/out")"
check "stale: ...and the last line is the STALE-FAIL summary" 1 "$(tail -n 1 "$TMP/out" | grep -c 'STALE-FAIL f-selftest.sh 14->20')"
printf '#!/usr/bin/env bash\necho "fake selftest: 100 case(s) passed"\n' > "$TMP/g-selftest.sh"
MUTATION_BASELINE_SUITES="$TMP/g-selftest.sh"; export MUTATION_BASELINE_SUITES
run --write >/dev/null; cp "$TMP/base.md" "$TMP/ggood.md"
sed 's/^| `g-selftest.sh` | 100 |/| `g-selftest.sh` | 92 |/; s/\*\*100\*\*/**92**/' "$TMP/ggood.md" > "$TMP/base.md"
rc=$(run); check "stale: 8 below but only 8 % (within 10 %) -> warns, exit 0" 0 "$rc"
check "stale: ...and it still prints the STALE warning" 1 "$(grep -c 'STALE .*g-selftest.sh  recorded 92' "$TMP/out")"
MUTATION_BASELINE_SUITES="$TMP/f-selftest.sh"; export MUTATION_BASELINE_SUITES
sed 's/^| `f-selftest.sh` | 20 |/| `f-selftest.sh` | 25 |/; s/\*\*20\*\*/**25**/' "$TMP/fgood.md" > "$TMP/base.md"
check "stale: a row ABOVE the measured count still FAILS (fall detection)" 1 "$(run)"
check "stale: a fall prints no STALE" 0 "$(grep -c STALE "$TMP/out")"
MUTATION_BASELINE_SUITES="$SAVE_SUITES"; export MUTATION_BASELINE_SUITES

# Overrides without the test-mode flag are ignored (the real defaults are used) and a warning is
# printed. Runs a copy of the script in a throwaway root holding one marked suite, so the real
# suites (this one included) are never re-run.
FR="$TMP/fakeroot"; mkdir -p "$FR/scripts" "$FR/scripts/tests" "$FR/benchmarks"
cp "$MB" "$FR/scripts/mutation-baseline.sh"
printf '#!/usr/bin/env bash\necho "real-default suite: 2 case(s) passed"\n' > "$FR/scripts/tests/real-selftest.sh"
env -u MUTATION_BASELINE_SELFTEST bash "$FR/scripts/mutation-baseline.sh" --write >"$TMP/out2" 2>&1
check "NEG: overrides without the flag -> warning printed" 1 "$(grep -c 'set but ignored' "$TMP/out2")"
check "NEG: overrides without the flag -> real defaults used" 1 "$(grep -c 'real-selftest.sh' "$FR/benchmarks/mutation-baseline.md")"
check "NEG: overrides without the flag -> fake suites not recorded" 0 "$(grep -c 'a-selftest.sh' "$FR/benchmarks/mutation-baseline.md")"

# ---- the set of suites is compared too: a row with no suite and a suite with no row both FAIL ----
# provenance: candidate; ttl: 2027-02-27; pinning: true
# A suite dropped from the glob used to pass silently (its row just went unchecked) and a suite with
# no row was only a printed NEW. Both are failures now, and `--write` re-records exactly the suites
# that ran, so rows and suites agree after it.
printf '#!/usr/bin/env bash\necho "fake selftest: 6 case(s) passed"\n' > "$TMP/e-selftest.sh"
cp "$TMP/good.md" "$TMP/base.md"
check "set: rows and suites agree (a, b) -> passes (control)" 0 "$(run)"
MUTATION_BASELINE_SUITES="$TMP/a-selftest.sh" ; export MUTATION_BASELINE_SUITES
check "set: a recorded row (b) whose suite did not run -> FAIL" 1 "$(run)"
check "set: ...and the MISSING line names it" 1 "$(grep -c 'MISSING  b-selftest.sh' "$TMP/out")"
MUTATION_BASELINE_SUITES="$TMP/a-selftest.sh $TMP/b-selftest.sh $TMP/e-selftest.sh"; export MUTATION_BASELINE_SUITES
check "set: a suite that ran with no row (e) -> FAIL" 1 "$(run)"
check "set: ...and the NEW line names it" 1 "$(grep -c 'NEW      e-selftest.sh' "$TMP/out")"
check "set: --write re-records exactly the suites that ran (a, b, e)" 0 "$(run --write)"
check "set: ...three rows and no stored total" 3 "$(grep -c '^| ' "$TMP/base.md" | awk '{print $1 - 1}')"
check "set: ...and check mode then passes" 0 "$(run)"
MUTATION_BASELINE_SUITES="$TMP/a-selftest.sh $TMP/b-selftest.sh"; export MUTATION_BASELINE_SUITES
check "set: the baseline now has a row (e) for a suite that is gone -> FAIL" 1 "$(run)"
cp "$TMP/good.md" "$TMP/base.md"

# ---- counts come from a recorded pass; check mode NEVER executes a suite -----------------------------
# provenance: candidate; ttl: 2027-02-27; pinning: true
# `make selftests` runs each suite once and records its count; check mode reads that count when the line is vouched for
# (same suite, same canonical command, zero exit, same tree identity, same run) and a suite with no vouched count has NO
# EVIDENCE: it is named on the last line (NO-COUNT) and fails. Each fake suite logs its own execution, so "read" and "ran" are
# told apart by the log, not by the verdict alone. --write must never read the record. The fake suites take their count and
# exit code from files next to them (c.cases / c.rc: a suite run through scripts/run-once.sh no longer sees the caller's
# environment), so a recorded line is a REAL run of the suite.
EV="$TMP/results.tsv"; XL="$TMP/exec.log"
for s in c d; do printf '#!/usr/bin/env bash\necho x >> "%s"\necho "fake: $(cat "%s/%s.cases" 2>/dev/null || echo 4) case(s) passed"\nexit "$(cat "%s/%s.rc" 2>/dev/null || echo 0)"\n' "$XL" "$TMP" "$s" "$TMP" "$s" > "$TMP/$s-selftest.sh"; done
SU2="$TMP/c-selftest.sh $TMP/d-selftest.sh"
runr() { EVIDENCE_RESULTS="$EV" EVIDENCE_RUN_ID=mb1 MUTATION_BASELINE_SUITES="$SU2" MUTATION_BASELINE_FILE="$TMP/base2.md" bash "$MB" "$@" >"$TMP/out3" 2>&1; echo $?; }
rec() { EVIDENCE_RESULTS="$EV" EVIDENCE_RUN_ID=mb1 bash "$RO" --quiet --count "$@" >/dev/null 2>&1; }
runs() { local n; n=$(grep -c . "$XL" 2>/dev/null); echo "${n:-0}"; }
recsuite() { rec "selftest:$TMP/$1-selftest.sh" -- bash "$TMP/$1-selftest.sh"; }   # a real, recorded run of a fake suite
: > "$XL"; rm -f "$EV"
echo 99 > "$TMP/c.cases"; recsuite c; rm -f "$TMP/c.cases"; : > "$XL"
check "--write executes the suites and ignores a recorded count (two rows of 4)" "0 2 2" "$(runr --write) $(runs) $(grep -c '| 4 |' "$TMP/base2.md")"
: > "$XL"; rm -f "$EV"; recsuite c; recsuite d; : > "$XL"
check "check mode: both counts recorded -> pass, NOTHING executed" "0 0" "$(runr) $(runs)"
check "check mode: it says where the counts came from" 1 "$(grep -c '2 suite count(s) from executed lines, 0 from cached PASS counts, of 2' "$TMP/out3")"
: > "$XL"; rm -f "$EV"; recsuite c; : > "$XL"
check "check mode: d has no count -> FAIL and nothing executed (the old gate ran it)" "1 0" "$(runr) $(runs)"
check "check mode: ...the last line names it as NO-COUNT" "mutation-baseline: NO-COUNT d-selftest.sh" "$(tail -n 1 "$TMP/out3")"
: > "$XL"; rm -f "$EV"; echo 2 > "$TMP/c.cases"; recsuite c; rm -f "$TMP/c.cases"; recsuite d; : > "$XL"
check "check mode: the recorded count is what is compared (2 < 4 -> FELL, no suite executed)" "1 0" "$(runr) $(runs)"
check "check mode: ...and the FELL line names the suite" 1 "$(grep -c 'FELL     c-selftest.sh  4 -> 2' "$TMP/out3")"
: > "$XL"; awk -F'\t' -v OFS='\t' '{$9="0000000000000000000000000000000000000000+clean"; print}' "$EV" > "$EV.t"; mv "$EV.t" "$EV"
check "check mode: a count line with another tree identity is NOT trusted (no count, nothing executed)" "1 0" "$(runr) $(runs)"
: > "$XL"; rm -f "$EV"
rec "selftest:$TMP/c-selftest.sh" -- bash -c "CASES=2 bash $TMP/c-selftest.sh"; recsuite d; : > "$XL"
check "check mode: a count line recorded under another argv (bash -c ...) is NOT trusted" "1 0" "$(runr) $(runs)"
: > "$XL"; rm -f "$EV"
echo 2 > "$TMP/c.cases"; echo 1 > "$TMP/c.rc"; recsuite c; rm -f "$TMP/c.cases" "$TMP/c.rc"; recsuite d; : > "$XL"
check "check mode: a FAILED recorded run's count is NOT trusted (no count, nothing executed)" "1 0" "$(runr) $(runs)"
: > "$XL"; rm -f "$EV"; echo 2 > "$TMP/c.cases"; recsuite c; rm -f "$TMP/c.cases"; recsuite d; printf 'garbage\n' >> "$EV"; : > "$XL"
check "check mode: a malformed results file is NOT trusted (no count, nothing executed)" "1 0" "$(runr) $(runs)"
: > "$XL"; rm -f "$EV"
check "check mode: no results file at all -> both NO-COUNT, nothing executed" "1 0" "$(runr) $(runs)"
: > "$XL"; rm -f "$EV"; recsuite c; recsuite d; : > "$XL"
(EVIDENCE_RESULTS="$EV" MUTATION_BASELINE_SUITES="$SU2" MUTATION_BASELINE_FILE="$TMP/base2.md" bash "$MB" >"$TMP/out3" 2>&1; echo $? >"$TMP/rc3")
check "check mode: with no run id nothing recorded is trusted (nothing executed)" "1 0" "$(cat "$TMP/rc3") $(runs)"

# ---- a suite served from the gate cache (a HIT): its count comes back in cache-counts.tsv ---------------------
# provenance: candidate; ttl: 2027-02-27; pinning: true
# scripts/evidence-record.sh record_cache_hit writes `v1 <suite> <key12> <run id> <count>` beside the results file when the wrapper's
# HIT carried the count its real run stored. probe_hit drives one script copy through the scenarios and prints a flag string:
# h = a recorded cache count is read, the gate passes, nothing is executed; l = a cache count BELOW the row is a named FELL (the cache
# cannot hide a fall); o = a line for another run id is no evidence; d = two lines for one suite are no evidence; n = no source at all
# is a named NO-COUNT on the last line; x = a malformed sidecar is no evidence.
HK="0123456789ab"
probe_hit() { # $1 = script path
  local sc="$1" rd="$TMP/hit-$RANDOM" h="" l="" o="" d="" n="" x="" cf
  mkdir -p "$rd"; cf="$rd/cache-counts.tsv"; : > "$XL"
  local base="$rd/base.md" res="$rd/results.tsv"
  MUTATION_BASELINE_FILE="$base" MUTATION_BASELINE_SUITES="$SU2" bash "$MB" --write >/dev/null 2>&1; : > "$XL"
  hit() { EVIDENCE_RESULTS="$res" EVIDENCE_RUN_ID=hitrun MUTATION_BASELINE_FILE="$base" MUTATION_BASELINE_SUITES="$SU2" bash "$sc" >"$rd/o" 2>&1; echo $?; }
  printf 'v1\t%s\t%s\thitrun\t4\n' "$TMP/c-selftest.sh" "$HK" > "$cf"; printf 'v1\t%s\t%s\thitrun\t4\n' "$TMP/d-selftest.sh" "$HK" >> "$cf"
  [[ "$(hit) $(runs)" == "0 0" ]] && h=h
  printf 'v1\t%s\t%s\thitrun\t4\n' "$TMP/c-selftest.sh" "$HK" > "$cf"; printf 'v1\t%s\t%s\thitrun\t3\n' "$TMP/d-selftest.sh" "$HK" >> "$cf"
  [[ "$(hit)" == 1 && "$(tail -n 1 "$rd/o")" == "mutation-baseline: FELL d-selftest.sh 4->3" ]] && l=l
  printf 'v1\t%s\t%s\thitrun\t4\n' "$TMP/c-selftest.sh" "$HK" > "$cf"; printf 'v1\t%s\t%s\tother\t4\n' "$TMP/d-selftest.sh" "$HK" >> "$cf"
  [[ "$(hit)" == 1 && "$(tail -n 1 "$rd/o")" == "mutation-baseline: NO-COUNT d-selftest.sh" ]] && o=o
  printf 'v1\t%s\t%s\thitrun\t4\n' "$TMP/c-selftest.sh" "$HK" > "$cf"; printf 'v1\t%s\t%s\thitrun\t9\nv1\t%s\t%s\thitrun\t4\n' "$TMP/d-selftest.sh" "$HK" "$TMP/d-selftest.sh" "$HK" >> "$cf"
  [[ "$(hit)" == 1 && "$(tail -n 1 "$rd/o")" == "mutation-baseline: NO-COUNT d-selftest.sh" ]] && d=d
  rm -f "$cf"; [[ "$(hit)" == 1 && "$(tail -n 1 "$rd/o")" == "mutation-baseline: NO-COUNT c-selftest.sh, d-selftest.sh" ]] && n=n
  printf 'v1\t%s\t%s\thitrun\t4\n' "$TMP/c-selftest.sh" "$HK" > "$cf"; printf 'v1\t%s\t%s\thitrun\t4\nnot a record\n' "$TMP/d-selftest.sh" "$HK" >> "$cf"
  [[ "$(hit)" == 1 && "$(tail -n 1 "$rd/o")" == "mutation-baseline: NO-COUNT c-selftest.sh, d-selftest.sh" ]] && x=x
  echo "$h$l$o$d$n$x"
}
check "cache counts: read, FELL named, other run / duplicate / malformed refused, no source named" "hlodnx" "$(probe_hit "$MB")"
# the gate runs under scripts/run-once.sh's clean environment (env -i + an allowlist): the run id and the results path must get through, or every
# cache count would look like another run's and be refused
envp=$(EVIDENCE_RESULTS="$TMP/envp/results.tsv" EVIDENCE_RUN_ID=envrun bash "$RO" envprobe -- bash -c 'printf "%s|%s\n" "$EVIDENCE_RUN_ID" "$EVIDENCE_RESULTS"' 2>&1 | head -1)
check "the clean environment passes EVIDENCE_RUN_ID and EVIDENCE_RESULTS through to the gate" "envrun|$TMP/envp/results.tsv" "$envp"
MR="$TMP/mutroot"; mkdir -p "$MR/scripts"
mutate_hit() { # $1 label, $2 sed expr, $3 flag that must disappear
  cp "$MB" "$MR/scripts/mutation-baseline.sh"
  local fb=$FAILED  # the echo below needs every check of this mutation, the applied-exactly-once one included, to have passed
  sed -i.bak "$2" "$MR/scripts/mutation-baseline.sh"; local ch; cat "$MB" > "$TMP/mb.cat"; ch=$(diff "$TMP/mb.cat" "$MR/scripts/mutation-baseline.sh" | grep -c '^>')
  check "mutation applied exactly once: $1" 1 "$ch"
  local got; got=$(probe_hit "$MR/scripts/mutation-baseline.sh")
  case "$got" in *"$3"*) check "mutation $1 -> flag $3 goes RED" "gone" "still-$3 ($got)" ;; *) check "mutation $1 -> flag $3 goes RED" gone gone ;; esac
  case "$got" in *"$3"*) ;; *) (( FAILED == fb && PRE_HIT == 1 )) && echo "MUTATION-RED: $1" ;; esac
}
# PRECONDITION (p651): the relocated, UNMUTATED copy must itself return the full flag set. Without it "flag gone" is vacuous (a copy that
# returns no flags passes every "goes RED" check). A failure here FAILs the suite and withholds every MUTATION-RED line of the family.
# provenance: candidate; ttl: 2027-02-27; pinning: true
cp "$MB" "$MR/scripts/mutation-baseline.sh"
PRE_HIT=0; pre_got=$(probe_hit "$MR/scripts/mutation-baseline.sh"); fp=$FAILED
check "precondition: the UNMUTATED relocated copy returns every cache-count flag" "hlodnx" "$pre_got"
(( FAILED == fp )) && PRE_HIT=1
mutate_hit "the cache count is not read" 's/^  if \[\[ -z "\$n" \&\& "\${1:-}" != "--write" \&\& -n "\$HIT_COUNTS" \]\]; then/  if false; then/' h
mutate_hit "run id of the cache line not compared" 's/ \&\& \$4 == run \&\& \$3 / \&\& $3 /' o
mutate_hit "a duplicate cache line is accepted" 's/if (c\[k\] == 1)/if (c[k] >= 1)/' d
mutate_hit "a malformed sidecar line does not void the file" 's/ NF != 5 || \$1 != "v1" { bad = 1 }//' x
mutate_hit "no-count suites do not fail" 's/^if \[\[ -n "\$NOCOUNT_SUM" \]\]; then/if false; then/' n
mutate_hit "NO-COUNT left off the last line" 's/^  \[\[ -z "\$NOCOUNT_SUM" \]\] || { line+=.*$/  :/' n

# ---- a failing suite: exit 2 AND the tail of its output, so the failure can be diagnosed ----------
# provenance: candidate; ttl: 2027-02-27; pinning: true
printf '#!/usr/bin/env bash\nfor i in $(seq 1 40); do echo "suite line $i"; done\nexit 1\n' > "$TMP/f-selftest.sh"
rm -f "$EV"
EVIDENCE_RESULTS="$EV" MUTATION_BASELINE_SUITES="$TMP/f-selftest.sh" MUTATION_BASELINE_FILE="$TMP/base4.md" bash "$MB" --write >"$TMP/out4" 2>&1; rc4=$?
check "failing suite: exit 2" 2 "$rc4"
check "failing suite: the last line of its output is printed, indented" 1 "$(grep -c '^    suite line 40$' "$TMP/out4")"
check "failing suite: only the last 30 lines (line 11 yes, line 10 no)" "1 0" "$(grep -c '^    suite line 11$' "$TMP/out4") $(grep -c '^    suite line 10$' "$TMP/out4")"

# ---- a red ENDS with one line that names the suites (scripts/run-once.sh records the last unindented line) ----
# provenance: candidate; ttl: 2027-02-27; pinning: true
# The CI log and the evidence record keep one line of a gate's output. probe_red drives one script copy through four reds and
# prints a flag string: f = a fall named on the LAST line with was->now, m = a missing row named, n = a new suite named,
# b = the last line bounded (<= 200 chars, the width run-once keeps).
probe_red() { # $1 = script path
  local sc="$1" rd="$TMP/red-$RANDOM" f="" m="" n="" b="" i last many=""
  mkdir -p "$rd"; local BF="$rd/base.md" suite_a="$TMP/a-selftest.sh" suite_b="$TMP/b-selftest.sh"
  MUTATION_BASELINE_FILE="$BF" MUTATION_BASELINE_SUITES="$suite_a $suite_b" bash "$MB" --write >/dev/null 2>&1
  red() { MUTATION_BASELINE_SUITES="$1" seedall; EVIDENCE_RESULTS="$SEEDEV" EVIDENCE_RUN_ID=mbseed MUTATION_BASELINE_FILE="$2" MUTATION_BASELINE_SUITES="$1" bash "$sc" >"$3" 2>&1; }
  # fall: a recorded 3 becomes 5, so the counted 3 FELL
  sed 's/^| `a-selftest.sh` | 3 |/| `a-selftest.sh` | 5 |/; s/^| \*\*total\*\* | \*\*7\*\* |/| **total** | **9** |/' "$BF" > "$rd/fell.md"
  red "$suite_a $suite_b" "$rd/fell.md" "$rd/o1"; last=$(tail -n 1 "$rd/o1")
  [[ "$last" == "mutation-baseline: FELL a-selftest.sh 5->3" ]] && f=f
  red "$suite_a" "$BF" "$rd/o2"; last=$(tail -n 1 "$rd/o2")
  [[ "$last" == "mutation-baseline: MISSING b-selftest.sh" ]] && m=m
  red "$suite_a $suite_b $TMP/e-selftest.sh" "$BF" "$rd/o3"; last=$(tail -n 1 "$rd/o3")
  [[ "$last" == "mutation-baseline: NEW e-selftest.sh" ]] && n=n
  printf '| selftest | cases |\n|---|---|\n' > "$rd/many.md"
  for i in 1 2 3 4 5; do printf '#!/usr/bin/env bash\necho "x: 1 case(s)"\n' > "$rd/a-very-long-suite-name-number-$i-selftest.sh"
    many+="$rd/a-very-long-suite-name-number-$i-selftest.sh "; printf '| `a-very-long-suite-name-number-%s-selftest.sh` | 9 |\n' "$i" >> "$rd/many.md"; done
  printf '| **total** | **45** |\n' >> "$rd/many.md"
  red "$many" "$rd/many.md" "$rd/o4"; last=$(tail -n 1 "$rd/o4")
  [[ ${#last} -le 200 && "$last" == "mutation-baseline: FELL a-very-long"* ]] && b=b
  echo "$f$m$n$b"
}
check "red: last line names the fall, the missing row and the new suite; bounded" "fmnb" "$(probe_red "$MB")"
mutate_red() { # $1 label, $2 sed expr, $3 flag that must disappear
  cp "$MB" "$MR/scripts/mutation-baseline.sh"
  local fb=$FAILED  # the echo below needs every check of this mutation, the applied-exactly-once one included, to have passed
  sed -i.bak "$2" "$MR/scripts/mutation-baseline.sh"; local ch; cat "$MB" > "$TMP/mb.cat"; ch=$(diff "$TMP/mb.cat" "$MR/scripts/mutation-baseline.sh" | grep -c '^>')
  check "mutation applied exactly once: $1" 1 "$ch"
  local got; got=$(probe_red "$MR/scripts/mutation-baseline.sh")
  case "$got" in *"$3"*) check "mutation $1 -> flag $3 goes RED" "gone" "still-$3 ($got)" ;; *) check "mutation $1 -> flag $3 goes RED" gone gone ;; esac
  case "$got" in *"$3"*) ;; *) (( FAILED == fb && PRE_RED == 1 )) && echo "MUTATION-RED: $1" ;; esac
}
# the relocated copy needs the same siblings as the real one (scripts/run-once.sh, a git root), AND its seeds must be recorded from that root: the
# seeded counts carry the tree identity (HEAD + clean/dirty) of the runner that recorded them, so seeds from $SR are another tree's evidence to a copy
# at $MR and probe_red returns no flag at all (every "goes RED" check below would pass vacuously). RO is restored after the family.
cp "$root/scripts/run-once.sh" "$MR/scripts/run-once.sh"; cp "$MB" "$MR/scripts/mutation-baseline.sh"; RO_SR="$RO"; RO="$MR/scripts/run-once.sh"
{ git -C "$MR" init -q && git -C "$MR" add -A && git -C "$MR" -c user.email=selftest@example.invalid -c user.name=selftest -c commit.gpgsign=false commit -q -m scratch; } >/dev/null 2>&1
cp "$MB" "$MR/scripts/mutation-baseline.sh"
PRE_RED=0; pre_got=$(probe_red "$MR/scripts/mutation-baseline.sh"); fp=$FAILED
check "precondition: the UNMUTATED relocated copy returns every red-line flag" "fmnb" "$pre_got"
(( FAILED == fp )) && PRE_RED=1
mutate_red "fall summary dropped" 's/^    FELL_SUM+=.*$/    :/' f
mutate_red "missing summary dropped" 's/; MISS_SUM+="[^"]*"//' m
mutate_red "new summary dropped" 's/; NEW_SUM+="[^"]*"//' n
mutate_red "bound removed" 's/^  (( ${#line} <= 190 )) || .*$/  :/' b

RO="$RO_SR"
# ---- --touched applies the SAME scope as a full pass (master-red follow-up: service-java-a/kotlin-a/kotlin-d module suites were "NEW") ----
printf '%s\t5\n' "prod-new/modules/service-java-a/scripts/tests/mod-selftest.sh" > "$TMP/t-out.tsv"
printf '%s\t5\n' "scripts/tests/inscope-selftest.sh" > "$TMP/t-in.tsv"
printf '| `a-selftest.sh` | 3 |\n| `b-selftest.sh` | 4 |\n| **total** | **7** |\n' > "$TMP/base.md"
run_touched() { MUTATION_BASELINE_SELFTEST=1 MUTATION_BASELINE_FILE="$TMP/base.md" bash "${2:-$MB}" --touched "$1" >"$TMP/tout" 2>&1; echo $?; }
check "touched: a module suite outside the glob is not reported NEW" "0 no" "$(run_touched "$TMP/t-out.tsv") $(grep -q 'NEW' "$TMP/tout" && echo yes || echo no)"
check "touched: a suite inside the glob without a row is still REFUSED" "1 yes" "$(run_touched "$TMP/t-in.tsv") $(grep -q 'NEW  *inscope-selftest.sh' "$TMP/tout" && echo yes || echo no)"
cp "$MB" "$TMP/mb-noscope.sh"; sed -i.bak 's/^    in_scope "\$tsuite" || continue.*$/    :/' "$TMP/mb-noscope.sh"
check "mutation applied exactly once: scope filter dropped" 1 "$(diff "$MB" "$TMP/mb-noscope.sh" | grep -c '^>')"
f0=$FAILED
check "mutation scope filter dropped -> the module-suite case goes RED" "1" "$(run_touched "$TMP/t-out.tsv" "$TMP/mb-noscope.sh")"
if (( FAILED == f0 )); then echo "MUTATION-RED: scope filter dropped"; fi

# ---- one selftest, one row: a duplicate row (a git union of two branches) FAILs and names both lines ----
# provenance: candidate; ttl: 2027-03-31; pinning: true
cp "$TMP/good.md" "$TMP/base.md"; grep -v '^| \*\*total\*\*' "$TMP/good.md" > "$TMP/uniq.md"; cp "$TMP/uniq.md" "$TMP/base.md"
check "dup: a file with unique rows passes" 0 "$(run)"
{ cat "$TMP/uniq.md"; printf '| `a-selftest.sh` | 3 |\n'; } > "$TMP/base.md"
check "dup: a selftest in two rows -> FAIL" 1 "$(run)"
la=$(grep -nF '| `a-selftest.sh` |' "$TMP/base.md" | sed -n 1p | cut -d: -f1); lb=$(grep -nF '| `a-selftest.sh` |' "$TMP/base.md" | sed -n 2p | cut -d: -f1)
check "dup: the failure names the selftest and both lines" 1 "$(grep -c "^  DUPLICATE .*a-selftest.sh.* (lines $la and $lb)" "$TMP/out")"
cp "$MB" "$TMP/mb-nodup.sh"; sed -i.bak 's/^if \[\[ -n "\$dup_rows" \]\]; then$/if false; then/' "$TMP/mb-nodup.sh"
check "mutation applied exactly once: duplicate check disabled" 1 "$(diff "$MB" "$TMP/mb-nodup.sh" | grep -c '^>')"
cp "$MB" "$TMP/mb-real.sh"; cp "$TMP/mb-nodup.sh" "$MB"; rc=$(run); cp "$TMP/mb-real.sh" "$MB"
check "mutation duplicate check disabled -> the duplicate case goes GREEN (so the real check is what turns it RED)" 0 "$rc"
cp "$TMP/good.md" "$TMP/base.md"

if (( FAILED > 0 )); then echo "mutation-baseline selftest: $FAILED of $CASES case(s) FAILED"; exit 1; fi
echo "mutation-baseline selftest: $CASES case(s) passed"
