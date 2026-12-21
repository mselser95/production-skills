#!/usr/bin/env bash
# registry-tsv-check-selftest.sh -- scripts/registry-tsv-check.py (gate `registry-tsv`) on fixture roots, never the real data:
#   a clean fixture is ok; a row whose TAB was typed as a literal `t` (`...-selftest.sht1` in selftest-weights.tsv, `...sht.` in
#   suite-inputs.tsv) FAILs naming file:line; a path that does not exist FAILs; a non-numeric weight FAILs; a wrong column count
#   FAILs; a time-budget row with a bad number or a missing suite path FAILs; a registry with no SPEC entry FAILs; a debt-ledger row
#   waives its finding and a stale one FAILs; globs and the `.` / tool: / @git tokens are not paths; the REAL tree is green;
#   MUTATION: with the path-exists check skipped the missing-path case goes unnoticed (the case is RED against that mutant).
# One line per case, then "N ok, M failed". Exit 0 | 1.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; the column shapes are the registries' present spelling.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
chk="$root/scripts/registry-tsv-check.py"
T="$(mktemp -d "${TMPDIR:-/tmp}/regtsv.XXXXXX")"; trap 'rm -rf "$T"' EXIT
ok=0; bad=0
pass() { echo "ok   $1"; ok=$((ok + 1)); }
fail() { echo "FAIL $1"; bad=$((bad + 1)); }
mk() { # fresh clean fixture root $T/r, with a single-spec registry set
  rm -rf "$T/r"; mkdir -p "$T/r/benchmarks" "$T/r/scripts/tests"
  : > "$T/r/scripts/tests/a-selftest.sh"; : > "$T/r/scripts/tests/b-selftest.sh"; : > "$T/r/Makefile"
  printf '# c\n%s\t5\n%s\t7.5\n' scripts/tests/a-selftest.sh scripts/tests/b-selftest.sh > "$T/r/benchmarks/selftest-weights.tsv"
  printf '# c\n@tools\ttool:awk\n%s\t.\n%s\tMakefile\t:(glob)scripts/tests/*.sh\tscripts/*/a-selftest.sh\t@git\ttool:bash\n' scripts/tests/a-selftest.sh scripts/tests/b-selftest.sh > "$T/r/benchmarks/suite-inputs.tsv"
  printf '# c\n*\t15\n%s\t70\twhy\n' scripts/tests/a-selftest.sh > "$T/r/benchmarks/time-budget.tsv"
}
run() { python3 -I -B "${CHK:-$chk}" --root "$T/r" >"$T/o" 2>&1; echo $?; }
expect() { # name want_rc "needle" ; runs the checker on the current fixture
  local rc; rc=$(run)
  if [[ "$rc" == "$2" ]] && { [[ -z "${3:-}" ]] || grep -qF -- "$3" "$T/o"; }; then pass "$1"; else fail "$1 (rc=$rc, want $2, needle '${3:-}'): $(head -c 300 "$T/o")"; fi
}
mk; expect "control: a clean fixture is ok" 0 "0 failure(s)"
sed -i.bak 's|a-selftest.sh\t5|a-selftest.sht1|' "$T/r/benchmarks/selftest-weights.tsv"; rm -f "$T/r/benchmarks/"*.bak
expect "selftest-weights: a literal t for the TAB (.sht1) FAILs with file:line" 1 "FAIL benchmarks/selftest-weights.tsv:2:"
if grep -q "literal 't'" "$T/o"; then pass "the finding says a literal t was typed for a TAB"; else fail "no literal-t hint: $(cat "$T/o")"; fi
mk; printf 'scripts/tests/a-selftest.sht.\t.\n' >> "$T/r/benchmarks/suite-inputs.tsv"
expect "suite-inputs: a path column ending sht. FAILs with file:line" 1 "FAIL benchmarks/suite-inputs.tsv:5:"
mk; printf 'scripts/tests/a-selftest.sh\tscripts/tests/nope.sh\n' >> "$T/r/benchmarks/suite-inputs.tsv"
expect "suite-inputs: a pathspec naming no file FAILs" 1 "pathspec matches nothing: 'scripts/tests/nope.sh'"
mk; printf 'scripts/tests/gone-selftest.sh\t3\n' >> "$T/r/benchmarks/selftest-weights.tsv"
expect "selftest-weights: a suite path that does not exist FAILs" 1 "path does not exist: 'scripts/tests/gone-selftest.sh'"
mk; printf 'scripts/tests/b-selftest.sh\tfast\n' >> "$T/r/benchmarks/selftest-weights.tsv"
expect "selftest-weights: a non-numeric weight FAILs" 1 "not a number: 'fast'"
mk; printf 'scripts/tests/b-selftest.sh 9\n' >> "$T/r/benchmarks/selftest-weights.tsv"
expect "selftest-weights: spaces for the TAB (one column) FAIL naming the count" 1 "1 column(s), expected 2"
mk; printf 'scripts/tests/b-selftest.sh\t9\textra\n' >> "$T/r/benchmarks/selftest-weights.tsv"
expect "selftest-weights: a third column FAILs" 1 "3 column(s), expected 2"
mk; printf 'scripts/tests/zzz-selftest.sh\t70\twhy\n' >> "$T/r/benchmarks/time-budget.tsv"
expect "time-budget: a suite path that does not exist FAILs" 1 "path does not exist: 'scripts/tests/zzz-selftest.sh'"
mk; printf 'some-gate\tslow\twhy\n' >> "$T/r/benchmarks/time-budget.tsv"
expect "time-budget: a non-numeric ceiling FAILs" 1 "not a number: 'slow'"
mk; printf 'some-gate\t40\n' >> "$T/r/benchmarks/time-budget.tsv"
expect "time-budget: a gate id (no slash) is a name, not a path" 0 "0 failure(s)"
mk; printf 'x\ty\n' > "$T/r/benchmarks/new-registry.tsv"
expect "a benchmarks/*.tsv with no SPEC entry FAILs" 1 "no entry in scripts/registry-tsv-check.py SPEC"
mk; printf 'scripts/tests/b-selftest.sh\tscripts/tests/nope.sh\n' >> "$T/r/benchmarks/suite-inputs.tsv"
printf 'benchmarks/suite-inputs.tsv\tscripts/tests/nope.sh\tr\n' > "$T/r/benchmarks/registry-tsv-debt.tsv"
expect "a debt-ledger row waives its finding (DEBT, rc 0)" 0 "DEBT benchmarks/suite-inputs.tsv"
mk; printf 'benchmarks/suite-inputs.tsv\tscripts/tests/nope.sh\tr\n' > "$T/r/benchmarks/registry-tsv-debt.tsv"
expect "a debt-ledger row matching no finding is stale and FAILs" 1 "stale row"
mk; printf '#optional-watch\tscripts/.later\n@gate\tg\tscripts/.later\tMakefile\n' > "$T/r/benchmarks/prepush-extra-inputs.tsv"
expect "optional-watch: a marked watch on a file that does not exist yet is ok" 0 "0 failure(s)"
mk; printf '@gate\tg\tscripts/.later\tMakefile\n' > "$T/r/benchmarks/prepush-extra-inputs.tsv"
expect "optional-watch: the same watch WITHOUT the marker FAILs" 1 "pathspec matches nothing: 'scripts/.later'"
mk; printf '#optional-watch\tscripts/.later\n@gate\tg\tscripts/.other\tMakefile\n' > "$T/r/benchmarks/prepush-extra-inputs.tsv"
expect "optional-watch: a marker covers only its exact value" 1 "pathspec matches nothing: 'scripts/.other'"
mk; : > "$T/r/scripts/.later"; printf '#optional-watch\tscripts/.later\n@gate\tg\tscripts/.later\n' > "$T/r/benchmarks/prepush-extra-inputs.tsv"
expect "optional-watch: a marker whose file now exists is stale and FAILs" 1 "drop the marker"
mk; : > "$T/r/benchmarks/empty-dir-probe.txt"; rm -rf "$T/r/benchmarks"
expect "no benchmarks/*.tsv at all is rc 2, never a pass" 2 "nothing was checked"
rc=$(python3 -I -B "$chk" >"$T/o" 2>&1; echo $?)
if [[ "$rc" == 0 ]]; then pass "the REAL tree is green (rc 0)"; else fail "the real tree is red: $(tail -5 "$T/o")"; fi
# MUTATION: skip the path-exists check; the missing-path case must then pass (= the case discriminates)
mk; printf 'scripts/tests/gone-selftest.sh\t3\n' >> "$T/r/benchmarks/selftest-weights.tsv"
sed 's|^        if T.exists(v) or v == "@tools":|        if True:|' "$chk" > "$T/mut.py"
if cmp -s "$chk" "$T/mut.py"; then fail "mutation: the sed matched nothing (the mutant is the original)"
else
  CHK="$T/mut.py" expect "mutation: with the path-exists check skipped the missing path goes unnoticed (RED)" 0 "0 failure(s)"
  expect "mutation: the real checker still FAILs the same fixture" 1 "path does not exist"
  # MUTATION 2: the marker honoured for every value (optional = anything) -> the exact-value case must go RED
  sed 's|None if v in optional else check_value("spec", v, T) for v in f\[2:\]|None if optional else check_value("spec", v, T) for v in f[2:]|' "$chk" > "$T/mut2.py"
  if cmp -s "$chk" "$T/mut2.py"; then fail "mutation 2: the sed matched nothing"; else
    mk; printf '#optional-watch\tscripts/.later\n@gate\tg\tscripts/.other\tMakefile\n' > "$T/r/benchmarks/prepush-extra-inputs.tsv"
    CHK="$T/mut2.py" expect "mutation: a marker honoured for every value lets an unmarked missing watch pass (RED)" 0 "0 failure(s)"
  fi
fi
echo "$ok ok, $bad failed"; [[ $bad -eq 0 ]]
