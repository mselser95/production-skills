#!/usr/bin/env bash
# stability-run-selftest.sh -- suite entry for benchmarks/stability-run-selftest.sh (the suite globs only see scripts/tests); runs it whole.
# The summary line is re-stated here, with the inner run's own counts, because prepush-summary.sh lint reads only this file and its includes.
# provenance: candidate; ttl: 2027-03-21; pinning: false
inner="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/benchmarks/stability-run-selftest.sh"
out=$(bash "$inner" "$@" 2>&1); rc=$?
printf '%s\n' "$out"
last=$(printf '%s\n' "$out" | grep -v '^[[:space:]]*$' | tail -n 1)
if [[ "$last" =~ ^([0-9]+)\ cases,\ ([0-9]+)\ failed$ ]]; then
  printf 'stability-run-selftest: %s cases, %s failed\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
fi
# MUTATION CASES (p747): the WRAPPER's own rules in benchmarks/stability-run.sh (the inner suite above plants its own mutants and is not repeated here).
# Each mutant is its own copy of the subject inside its OWN fresh scratch root, the anchor must hit exactly once, the mutant must differ from the original
# (cmp guard) and must parse (bash -n). The real copy must print EXACTLY <real-want> and the mutant EXACTLY <mut-want> ("rc|output", root masked as <fx>).
# mcase also runs every mutant as a CRASH (syntax error planted on its own line) and a NEUTER (replacement == original): neither may print MUTATION-RED.
mut_inner=${BASH_REMATCH[1]:-0}; mut_n=0; mut_fail=0
mrun() { # root script args... -> rc|output
  local d=$1 s=$2 o r; shift 2
  o="$(cd "$d" && bash "benchmarks/$s" "$@" 2>&1 </dev/null)"; r=$?
  printf '%s|%s' "$r" "${o//"$d"/<fx>}"
}
mutant() { # name anchor replacement real-want mut-want args...
  local name=$1 md r m red=0; local -a margs=("${@:6}")
  mut_n=$((mut_n + 1))
  md="$(mktemp -d "${TMPDIR:-/tmp}/stabmut-$name.XXXXXX")" || { echo "  FAIL [mutation $name]: no scratch root" >&2; mut_fail=$((mut_fail + 1)); return 0; }
  mkdir -p "$md/benchmarks"; printf 'echo ok\n' >"$md/st.sh"; cp "$(dirname "$inner")/stability-run.sh" "$md/benchmarks/real.sh"
  if ! OLD="$2" NEW="$3" SRC="$md/benchmarks/real.sh" OUT="$md/benchmarks/mut.sh" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$md/benchmarks/real.sh" "$md/benchmarks/mut.sh" || [[ ! -s "$md/benchmarks/mut.sh" ]]; then
    echo "  FAIL [mutation $name]: anchor not found exactly once, or the mutant is empty or identical to the original" >&2; mut_fail=$((mut_fail + 1)); rm -rf "$md"; return 0
  fi
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  if ! bash -n "$md/benchmarks/mut.sh" 2>/dev/null; then
    echo "  FAIL [mutation $name]: the mutant does not parse (a crash is not RED)" >&2; mut_fail=$((mut_fail + 1)); rm -rf "$md"; return 0
  fi
  r="$(mrun "$md" real.sh "${margs[@]}")"; m="$(mrun "$md" mut.sh "${margs[@]}")"
  if [[ "$r" == "$4" && "$m" == "$5" ]]; then red=1; fi
  if (( red == 1 )); then echo "MUTATION-RED: $name"
  else echo "  FAIL [mutation $name not RED]: real='$r' want '$4'; mutant='$m' want '$5'" >&2; mut_fail=$((mut_fail + 1)); fi
  rm -rf "$md"
}
mcase() { # same arguments as mutant
  local a=("$@") o
  mutant "$@"
  a[2]="${a[2]}"$'\n    @@@ ( syntax error'
  o="$(mutant "${a[@]}" 2>&1)"
  [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]] || { echo "  FAIL [mutation $1]: the CRASH proof was not refused: ${o:0:200}" >&2; mut_fail=$((mut_fail + 1)); }
  a=("$@"); a[2]="${a[1]}"
  o="$(mutant "${a[@]}" 2>&1)"
  [[ "$o" == *"FAIL [mutation $1"* && "$o" != *MUTATION-RED* ]] || { echo "  FAIL [mutation $1]: the NEUTER proof was not refused: ${o:0:200}" >&2; mut_fail=$((mut_fail + 1)); }
}
# 1. the "N must be an integer" rule dropped -> a non-integer N falls through to the next rule and is refused with ITS text
mcase n-integer-rule-dropped '[[ "$n" =~ ^[0-9]+$ ]] ||' 'true ||' \
  "2|stability-run: N must be a positive integer, got '-3'" \
  "2|stability-run: N must be at least 2 (one run cannot show variation), got -3" -n -3 st.sh
# 2. the N>=2 floor lowered to 1 -> one run, which cannot show variation, is reported STABLE
mcase n-floor-lowered '(( n >= 2 )) ||' '(( n >= 1 )) ||' \
  "2|stability-run: N must be at least 2 (one run cannot show variation), got 1" \
  "0|$(printf '%-15s %s  runs=1 rcs=0 distinct_hashes=1' STABLE st.sh)" -n 1 st.sh
# 3. the "no selftest given" refusal dropped -> a report over zero selftests is refused only by the late zero-runs guard, with another text
mcase no-selftest-rule-dropped '(( $# >= 1 )) ||' '(( $# >= 0 )) ||' \
  "2|stability-run: no selftest given; a stability report over zero runs attests nothing" \
  "2|stability-run: zero runs executed" -n 2
mut_total=$((mut_inner + mut_n))
printf 'stability-run-selftest: %s cases (inner %s + %s wrapper mutation cases), %s failed\n' "$mut_total" "$mut_inner" "$mut_n" "$mut_fail"
(( mut_fail == 0 )) || rc=1
exit "$rc"
