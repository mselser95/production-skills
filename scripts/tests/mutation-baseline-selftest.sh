#!/usr/bin/env bash
# mutation-baseline-selftest.sh -- scripts/mutation-baseline.sh check mode must fail when the
# recorded **total** line differs from the sum of the recorded rows (it used to compare rows only).
# provenance: candidate
# ttl: 2027-01-20
# Drives the script through its MUTATION_BASELINE_FILE / MUTATION_BASELINE_SUITES overrides with a
# tiny fake suite, so it does not re-run the repo's selftests.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MB="${MB_SCRIPT:-$root/scripts/mutation-baseline.sh}"
TMP=$(mktemp -d) || exit 2
trap 'rm -rf "$TMP"' EXIT
printf '#!/usr/bin/env bash\necho "fake selftest: 3 case(s) passed"\n' > "$TMP/a-selftest.sh"
printf '#!/usr/bin/env bash\necho "fake selftest: 4 case(s) passed"\n' > "$TMP/b-selftest.sh"
export MUTATION_BASELINE_SELFTEST=1
export MUTATION_BASELINE_SUITES="$TMP/a-selftest.sh $TMP/b-selftest.sh" MUTATION_BASELINE_FILE="$TMP/base.md"

CASES=0; FAILED=0
check() { CASES=$((CASES+1)); if [ "$2" = "$3" ]; then printf '  ok   %-62s %s\n' "$1" "$3"
  else printf '  FAIL %-62s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED+1)); fi; }
run() { bash "$MB" "$@" >"$TMP/out" 2>&1; echo $?; }

check "--write records a baseline" 0 "$(run --write)"
check "check mode on a fresh baseline passes" 0 "$(run)"
check "recorded total equals the row sum (7)" 7 "$(grep -E '^\| \*\*total\*\*' "$TMP/base.md" | grep -oE '[0-9]+' | head -1)"

cp "$TMP/base.md" "$TMP/good.md"
sed 's/^| \*\*total\*\* | \*\*7\*\* |/| **total** | **9** |/' "$TMP/good.md" > "$TMP/base.md"
check "NEG: total inflated above the row sum -> FAIL" 1 "$(run)"
grep -q 'recorded \*\*total\*\* (9) != sum' "$TMP/out" && r=named || r=unnamed
check "NEG: the failure names total vs sum" named "$r"
sed 's/^| \*\*total\*\* | \*\*7\*\* |/| **total** | **5** |/' "$TMP/good.md" > "$TMP/base.md"
check "NEG: total deflated below the row sum -> FAIL" 1 "$(run)"
grep -v '^| \*\*total\*\*' "$TMP/good.md" > "$TMP/base.md"
check "NEG: missing total line -> FAIL" 1 "$(run)"
sed -e 's/^| `a-selftest.sh` | 3 |/| `a-selftest.sh` | 5 |/' -e 's/^| \*\*total\*\* | \*\*7\*\* |/| **total** | **9** |/' "$TMP/good.md" > "$TMP/base.md"
check "a consistent baseline whose row FELL still FAILs (existing gate kept)" 1 "$(run)"

# Overrides without the test-mode flag are ignored (the real defaults are used) and a warning is
# printed. Runs a copy of the script in a throwaway root holding one marked suite, so the real
# suites (this one included) are never re-run.
FR="$TMP/fakeroot"; mkdir -p "$FR/scripts" "$FR/scripts/tests" "$FR/benchmarks"
cp "$MB" "$FR/scripts/mutation-baseline.sh"
printf '#!/usr/bin/env bash\necho scripts/tests/real-selftest.sh\n' > "$FR/scripts/evidence-record.sh"   # the runner's list (stub)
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
check "set: ...three rows plus the total" 4 "$(grep -c '^| ' "$TMP/base.md" | awk '{print $1 - 1}')"
check "set: ...and check mode then passes" 0 "$(run)"
MUTATION_BASELINE_SUITES="$TMP/a-selftest.sh $TMP/b-selftest.sh"; export MUTATION_BASELINE_SUITES
check "set: the baseline now has a row (e) for a suite that is gone -> FAIL" 1 "$(run)"
cp "$TMP/good.md" "$TMP/base.md"

# ---- counts from the single recorded pass (scripts/run-once.sh) -------------------------------
# provenance: candidate; ttl: 2027-02-27; pinning: true
# `make selftests` runs each suite once and records its count; check mode reads that count when the
# line is vouched for (same suite, same canonical command, zero exit, same tree identity, same run) and
# executes the suite when it is not. Each fake suite logs its own execution, so "read" and "ran"
# are told apart by the log, not by the verdict alone. --write must never read the record. The fake
# suites take their count and exit code from files next to them (c.cases / c.rc: a suite run through
# scripts/run-once.sh no longer sees the caller's environment), so a recorded line is a REAL run of the suite.
RO="$root/scripts/run-once.sh"; EV="$TMP/results.tsv"; XL="$TMP/exec.log"
for s in c d; do printf '#!/usr/bin/env bash\necho x >> "%s"\necho "fake: $(cat "%s/%s.cases" 2>/dev/null || echo 4) case(s) passed"\nexit "$(cat "%s/%s.rc" 2>/dev/null || echo 0)"\n' "$XL" "$TMP" "$s" "$TMP" "$s" > "$TMP/$s-selftest.sh"; done
SU2="$TMP/c-selftest.sh $TMP/d-selftest.sh"
runr() { EVIDENCE_RESULTS="$EV" EVIDENCE_RUN_ID=mb1 MUTATION_BASELINE_SUITES="$SU2" MUTATION_BASELINE_FILE="$TMP/base2.md" bash "$MB" "$@" >"$TMP/out3" 2>&1; echo $?; }
rec() { EVIDENCE_RESULTS="$EV" EVIDENCE_RUN_ID=mb1 bash "$RO" --quiet --count "$@" >/dev/null 2>&1; }
runs() { local n; n=$(grep -c . "$XL" 2>/dev/null); echo "${n:-0}"; }
recsuite() { rec "selftest:$TMP/$1-selftest.sh" -- bash "$TMP/$1-selftest.sh"; }   # a real, recorded run of a fake suite
: > "$XL"; rm -f "$EV"
echo 99 > "$TMP/c.cases"; recsuite c; rm -f "$TMP/c.cases"; : > "$XL"
check "--write executes the suites and ignores a recorded count (two rows of 4)" "0 2 2" "$(runr --write) $(runs) $(grep -c '| 4 |' "$TMP/base2.md")"
: > "$XL"; rm -f "$EV"; recsuite c; : > "$XL"
check "check mode: a recorded count is read, only the unrecorded suite is executed" "0 1" "$(runr) $(runs)"
check "check mode: it says how many counts came from the single pass" 1 "$(grep -c '1 of 2 suite count(s) read from the single recorded pass' "$TMP/out3")"
: > "$XL"; rm -f "$EV"; echo 2 > "$TMP/c.cases"; recsuite c; rm -f "$TMP/c.cases"; recsuite d; : > "$XL"
check "check mode: the recorded count is what is compared (2 < 4 -> FELL, no suite executed)" "1 0" "$(runr) $(runs)"
check "check mode: ...and the FELL line names the suite" 1 "$(grep -c 'FELL     c-selftest.sh  4 -> 2' "$TMP/out3")"
: > "$XL"; awk -F'\t' -v OFS='\t' '{$9="0000000000000000000000000000000000000000+clean"; print}' "$EV" > "$EV.t"; mv "$EV.t" "$EV"
check "check mode: a count line with another tree identity is NOT trusted (suites executed, 4 >= 4)" "0 2" "$(runr) $(runs)"
: > "$XL"; rm -f "$EV"
rec "selftest:$TMP/c-selftest.sh" -- bash -c "CASES=2 bash $TMP/c-selftest.sh"; : > "$XL"
check "check mode: a count line recorded under another argv (bash -c ...) is NOT trusted" "0 2" "$(runr) $(runs)"
: > "$XL"; rm -f "$EV"
echo 2 > "$TMP/c.cases"; echo 1 > "$TMP/c.rc"; recsuite c; rm -f "$TMP/c.cases" "$TMP/c.rc"; : > "$XL"
check "check mode: a FAILED recorded run's count is NOT trusted (suites executed)" "0 2" "$(runr) $(runs)"
: > "$XL"; rm -f "$EV"; echo 2 > "$TMP/c.cases"; recsuite c; rm -f "$TMP/c.cases"; printf 'garbage\n' >> "$EV"; : > "$XL"
check "check mode: a malformed results file is NOT trusted (suites executed)" "0 2" "$(runr) $(runs)"
: > "$XL"; rm -f "$EV"
check "check mode: no results file at all -> both executed" "0 2" "$(runr) $(runs)"
: > "$XL"; rm -f "$EV"; recsuite c; : > "$XL"
(EVIDENCE_RESULTS="$EV" MUTATION_BASELINE_SUITES="$SU2" MUTATION_BASELINE_FILE="$TMP/base2.md" bash "$MB" >"$TMP/out3" 2>&1; echo $? >"$TMP/rc3")
check "check mode: with no run id nothing recorded is trusted (both executed)" "0 2" "$(cat "$TMP/rc3") $(runs)"

# ---- a failing suite: exit 2 AND the tail of its output, so the failure can be diagnosed ----------
# provenance: candidate; ttl: 2027-02-27; pinning: true
printf '#!/usr/bin/env bash\nfor i in $(seq 1 40); do echo "suite line $i"; done\nexit 1\n' > "$TMP/f-selftest.sh"
rm -f "$EV"
EVIDENCE_RESULTS="$EV" MUTATION_BASELINE_SUITES="$TMP/f-selftest.sh" MUTATION_BASELINE_FILE="$TMP/base4.md" bash "$MB" --write >"$TMP/out4" 2>&1; rc4=$?
check "failing suite: exit 2" 2 "$rc4"
check "failing suite: the last line of its output is printed, indented" 1 "$(grep -c '^    suite line 40$' "$TMP/out4")"
check "failing suite: only the last 30 lines (line 11 yes, line 10 no)" "1 0" "$(grep -c '^    suite line 11$' "$TMP/out4") $(grep -c '^    suite line 10$' "$TMP/out4")"

# ---- the suite list is the RUNNER's: module suites are counted, an uncounted runner suite is RED ----
# provenance: candidate; ttl: 2027-03-06; pinning: true
# A fixture tree holds the REAL evidence-record.sh (its SUITE_REQUIRED / SUITE_TEMPLATE emptied, asserted) and a
# module suite under prod-new/modules/m/scripts/tests/. The producer must count it through `--list suites`.
real_er="$root/scripts/evidence-record.sh"
MT="$TMP/modtree"; mkdir -p "$MT/scripts/tests" "$MT/benchmarks" "$MT/prod-new/modules/m/scripts/tests"
cp "$MB" "$MT/scripts/mutation-baseline.sh"
cp "$root/scripts/run-once.sh" "$MT/scripts/run-once.sh"
awk '/^SUITE_(REQUIRED|TEMPLATE)=\($/ {print substr($0,1,length($0)-1) "()"; skip=1; next} skip && /^\)$/ {skip=0; next} !skip {print}' "$real_er" > "$MT/scripts/evidence-record.sh"
check "fixture runner: SUITE_REQUIRED and SUITE_TEMPLATE emptied (mutation applied)" 2 "$(grep -c '^SUITE_\(REQUIRED\|TEMPLATE\)=()$' "$MT/scripts/evidence-record.sh")"
printf '#!/usr/bin/env bash\necho "core: 3 ok"\n' > "$MT/scripts/tests/core-selftest.sh"
printf '#!/usr/bin/env bash\necho "module suite: 5 ok, 0 failed"\n' > "$MT/prod-new/modules/m/scripts/tests/mod-selftest.sh"
mbrun() { ( cd "$MT" && env -u MUTATION_BASELINE_SUITES -u MUTATION_BASELINE_FILE bash scripts/mutation-baseline.sh "$@" >"$TMP/mbout" 2>&1; echo $? ); }
check "runner list: --write succeeds over a tree with a module suite" 0 "$(mbrun --write)"
check "runner list: the module suite has a row with its count (5)" 1 "$(grep -c '^| `mod-selftest.sh` | 5 |' "$MT/benchmarks/mutation-baseline.md")"
check "runner list: total is core+module (8)" 1 "$(grep -c '^| \*\*total\*\* | \*\*8\*\* |' "$MT/benchmarks/mutation-baseline.md")"
check "runner list: check mode passes (control)" 0 "$(mbrun)"
# a runner suite the producer does not count -> RED (selftest-only overrides: runner real, suites narrowed)
nm() { ( cd "$MT" && MUTATION_BASELINE_SELFTEST=1 MUTATION_BASELINE_RUNNER=scripts/evidence-record.sh MUTATION_BASELINE_SUITES="scripts/tests/core-selftest.sh" MUTATION_BASELINE_FILE="$TMP/nm.md" bash scripts/mutation-baseline.sh --write >"$TMP/mbout" 2>&1; echo $? ); }
check "NEG: a suite the runner runs but the producer omits -> exit 2" 2 "$(nm)"
check "NEG: ...and the message names the module suite" 1 "$(grep -c 'runs prod-new/modules/m/scripts/tests/mod-selftest.sh and this producer does not count it' "$TMP/mbout")"
# the runner cannot list -> RED, never an empty baseline
mv "$MT/scripts/evidence-record.sh" "$MT/scripts/er.bak"; printf '#!/usr/bin/env bash\necho scripts/tests/core-selftest.sh\nexit 3\n' > "$MT/scripts/evidence-record.sh"
check "NEG: a runner that lists then exits non-zero -> exit 2" 2 "$(mbrun --write)"
mv "$MT/scripts/er.bak" "$MT/scripts/evidence-record.sh"
# an unparsable summary -> RED
printf '#!/usr/bin/env bash\necho "all good, nothing to count"\n' > "$MT/prod-new/modules/m/scripts/tests/mod-selftest.sh"
check "NEG: a module suite whose summary has no count -> exit 2" 2 "$(mbrun --write)"
check "NEG: ...and the message says it cannot read a count" 1 "$(grep -c 'cannot read a case count from mod-selftest.sh' "$TMP/mbout")"
printf '#!/usr/bin/env bash\necho "module suite: 0 ok"\n' > "$MT/prod-new/modules/m/scripts/tests/mod-selftest.sh"
check "NEG: a summary of 0 cases -> exit 2 (never a silent 0 row)" 2 "$(mbrun --write)"
printf '#!/usr/bin/env bash\necho "module suite: 2 ok"\n' > "$MT/prod-new/modules/m/scripts/tests/mod-selftest.sh"
mkdir -p "$MT/prod-new/modules/n/scripts/tests"; cp "$MT/prod-new/modules/m/scripts/tests/mod-selftest.sh" "$MT/prod-new/modules/n/scripts/tests/mod-selftest.sh"
check "NEG: two suites with one file name -> exit 2" 2 "$(mbrun --write)"

# ---- review fixes: runner override gated, writes never overridden, recorded 0, skipped suites, listed non-file ----
# provenance: candidate; ttl: 2027-03-06; pinning: true
printf '#!/usr/bin/env bash\necho scripts/tests/bogus-selftest.sh\n' > "$TMP/fake-runner.sh"
rm -f "$FR/benchmarks/mutation-baseline.md"
env -u MUTATION_BASELINE_SELFTEST -u MUTATION_BASELINE_SUITES MUTATION_BASELINE_RUNNER="$TMP/fake-runner.sh" bash "$FR/scripts/mutation-baseline.sh" --write >"$TMP/out5" 2>&1
check "runner override without the marker: ignored with a warning" 1 "$(grep -c 'MUTATION_BASELINE_RUNNER are set but ignored' "$TMP/out5")"
check "runner override without the marker: the real runner's list was used (real-selftest.sh)" 1 "$(grep -c 'real-selftest.sh' "$FR/benchmarks/mutation-baseline.md")"
rm -f "$TMP/guard.md"
check "NEG: marker exported + overridden suites + --write with no FILE -> exit 2" 2 "$( ( cd "$FR" && MUTATION_BASELINE_SELFTEST=1 MUTATION_BASELINE_SUITES="$TMP/a-selftest.sh" env -u MUTATION_BASELINE_FILE bash scripts/mutation-baseline.sh --write >"$TMP/out6" 2>&1; echo $? ) )"
check "NEG: ...it says it refuses and the real baseline is untouched" "1 1" "$(grep -c 'refusing to write a baseline from an overridden suite list' "$TMP/out6") $(grep -c 'real-selftest.sh' "$FR/benchmarks/mutation-baseline.md")"
check "NEG: marker exported + overridden runner + --write with no FILE -> exit 2" 2 "$( ( cd "$FR" && MUTATION_BASELINE_SELFTEST=1 MUTATION_BASELINE_RUNNER="$TMP/fake-runner.sh" env -u MUTATION_BASELINE_FILE -u MUTATION_BASELINE_SUITES bash scripts/mutation-baseline.sh --write >"$TMP/out6" 2>&1; echo $? ) )"
# a recorded count of 0 is not trusted (the suite runs, and the self-run rule refuses 0)
: > "$XL"; rm -f "$EV"; echo 0 > "$TMP/c.cases"; recsuite c; : > "$XL"
check "NEG: a RECORDED 0 is not trusted: exit 2 and the suite ran itself" "2 1" "$(runr) $(runs)"
rm -f "$TMP/c.cases" "$EV"; : > "$XL"
# a suite that says it skipped keeps its previous value
printf '#!/usr/bin/env bash\necho "SKIP: node not found"\necho "0 ok, 0 failed, 1 skipped"\n' > "$TMP/s-selftest.sh"
printf '| selftest | cases |\n|---|---|\n| `s-selftest.sh` | 7 |\n| **total** | **7** |\n' > "$TMP/skip.md"
skr() { env -u CI -u GITHUB_ACTIONS ${SKENV:-} MUTATION_BASELINE_SELFTEST=1 MUTATION_BASELINE_SUITES="$TMP/s-selftest.sh" MUTATION_BASELINE_FILE="$TMP/skip.md" bash "$MB" "$@" >"$TMP/out7" 2>&1; echo $?; }
check "skipped suite: check mode passes (no FELL, no exit 2)" 0 "$(skr)"
check "skipped suite: reported as skipped on this platform, previous value kept" 1 "$(grep -c 's-selftest.sh skipped on this platform -- keeping its recorded 7' "$TMP/out7")"
check "skipped suite: --write keeps the row at 7" "0 1" "$(skr --write) $(grep -c '^| `s-selftest.sh` | 7 |' "$TMP/skip.md")"
check "skipped suite: the final summary counts the kept row" 1 "$(grep -c 'kept 1 row(s) for suites skipped on this platform: s-selftest.sh' "$TMP/out7")"
printf '| selftest | cases |\n|---|---|\n| `s-selftest.sh` | 7 |\n| **total** | **7** |\n' > "$TMP/skip.md"
check "NEG: skipped suite under CI=true -> exit 2 (a 0-ok suite always fails in CI)" 2 "$(SKENV=CI=true skr)"
check "NEG: skipped suite under GITHUB_ACTIONS=true -> exit 2" 2 "$(SKENV=GITHUB_ACTIONS=true skr)"
check "NEG: skipped suite under CI=1 -> exit 2 (any non-empty CI)" 2 "$(SKENV=CI=1 skr)"
printf '#!/usr/bin/env bash\necho "SKIP: docker not found"\necho "0 ok, 0 failed, 1 skipped"\n' > "$TMP/s-selftest.sh"
check "NEG: skipped suite whose reason is docker (not a listed one) -> exit 2" 2 "$(skr)"
printf '#!/usr/bin/env bash\necho "SKIP: node not found"\necho "0 ok, 0 failed, 1 skipped"\n' > "$TMP/s-selftest.sh"
printf '#!/usr/bin/env bash\necho "0 ok, 0 failed, 3 skipped"\n' > "$TMP/s-selftest.sh"
check "NEG: skipped suite with no named reason -> exit 2" 2 "$(skr)"
printf '#!/usr/bin/env bash\necho "SKIP: node not found"\necho "0 ok, 0 failed, 1 skipped"\n' > "$TMP/s-selftest.sh"
# the repo's own baseline, spelled four ways, is never overwritten by an overridden run
RB="$MT/benchmarks/mutation-baseline.md"; printf 'REAL\n' > "$RB"; ln -sfn "$MT/benchmarks" "$MT/benchlink"; ln -sfn "$RB" "$MT/reallink.md"
gw() { ( cd "$MT" && MUTATION_BASELINE_SELFTEST=1 MUTATION_BASELINE_RUNNER=scripts/evidence-record.sh MUTATION_BASELINE_SUITES="$TMP/a-selftest.sh" MUTATION_BASELINE_FILE="$1" bash scripts/mutation-baseline.sh --write >"$TMP/out8" 2>&1; echo $? ); }
printf '#!/usr/bin/env bash\necho %s\n' "$TMP/a-selftest.sh" > "$MT/scripts/evidence-record.sh"
check "NEG: guard: FILE relative benchmarks/mutation-baseline.md -> 2" 2 "$(gw benchmarks/mutation-baseline.md)"
check "NEG: guard: FILE absolute -> 2" 2 "$(gw "$RB")"
check "NEG: guard: FILE through a symlinked file -> 2" 2 "$(gw "$MT/reallink.md")"
check "NEG: guard: FILE through ./benchmarks/../benchlink/.. spelling -> 2" 2 "$(gw ./benchmarks/../benchlink/mutation-baseline.md)"
ln -f "$RB" "$MT/hard.md"
check "NEG: guard: FILE a HARDLINK of the baseline -> 2" 2 "$(gw "$MT/hard.md")"
check "guard: the real baseline is untouched" REAL "$(cat "$RB")"
check "guard: a tmp FILE still writes" 0 "$(gw "$TMP/guard-ok.md")"
printf '| selftest | cases |\n|---|---|\n| **total** | **0** |\n' > "$TMP/skip.md"
check "NEG: skipped suite with no previous row -> exit 2" 2 "$(skr)"
# the runner lists a path that is not a file -> RED
printf '#!/usr/bin/env bash\necho scripts/tests/core-selftest.sh\necho scripts/tests/ghost-selftest.sh\n' > "$MT/scripts/evidence-record.sh"
check "NEG: the runner lists a path that is not a file -> exit 2" 2 "$(mbrun --write)"
check "NEG: ...and the message names it" 1 "$(grep -c 'the runner lists scripts/tests/ghost-selftest.sh but it is not a file' "$TMP/mbout")"

if (( FAILED > 0 )); then echo "mutation-baseline selftest: $FAILED of $CASES case(s) FAILED"; exit 1; fi
echo "mutation-baseline selftest: $CASES case(s) passed"
