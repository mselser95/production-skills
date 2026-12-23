#!/usr/bin/env bash
# stability-run-selftest.sh -- benchmarks/stability-run.sh classifies selftests by N sequential runs. Fixture selftests are generated in scratch:
# one stable, one flaky (rc alternates through a counter file), one with nondeterministic output (rc constant) and one whose only variation is a timing
# (must stay STABLE). Cases: each classification, the TSV row per selftest, exit non-zero on FLAKY (and zero without), N<2 and an empty list refused,
# plus one mutation per branch of the subject, each of which must turn a case RED. STABILITY_RUN=<file> swaps the subject.
# provenance: candidate; ttl: 2027-03-21; pinning: false
# Exit: 0 all cases ok - 1 a case failed - 2 cannot run.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
sub="${STABILITY_RUN:-$root/benchmarks/stability-run.sh}"
[[ -f "$sub" ]] || { echo "FAIL: missing $sub" >&2; exit 2; }
T="$(mktemp -d "${TMPDIR:-/tmp}/stability-run-selftest.XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT
CASES=0; FAILED=0
check() { CASES=$((CASES + 1)); if [[ "$2" == "$3" ]]; then printf '  ok   %-72s %s\n' "$1" "$3"; else printf '  FAIL %-72s expected=%s actual=%s\n' "$1" "$2" "$3" >&2; FAILED=$((FAILED + 1)); fi; }

cat > "$T/stable-selftest.sh" <<'FIX'
#!/usr/bin/env bash
echo "case one ok"; echo "case two ok"; exit 0
FIX
cat > "$T/flaky-selftest.sh" <<'FIX'
#!/usr/bin/env bash
f="${0%/*}/flaky.count"; c=$(cat "$f" 2>/dev/null || echo 0); echo $((c + 1)) > "$f"
echo "same output"; exit $((c % 2))
FIX
cat > "$T/nondet-selftest.sh" <<'FIX'
#!/usr/bin/env bash
f="${0%/*}/nondet.count"; c=$(cat "$f" 2>/dev/null || echo 0); echo $((c + 1)) > "$f"
echo "run number $c"; exit 0
FIX
cat > "$T/timed-selftest.sh" <<'FIX'
#!/usr/bin/env bash
f="${0%/*}/timed.count"; c=$(cat "$f" 2>/dev/null || echo 0); echo $((c + 1)) > "$f"
echo "case ok (${c}3ms)"; echo "done in 1$c.5s"; echo "real 0m0.${c}1s"; exit 0
FIX
cat > "$T/mktemp-selftest.sh" <<'FIX'
#!/usr/bin/env bash
# prints a fresh mktemp path every run (suffix forced to look random: a digit and a letter, as the mask requires)
mkdir -p "${0%/*}/tmp"
while :; do d=$(mktemp -d "${0%/*}/tmp/fx.XXXXXXXX"); [[ "${d##*.}" =~ [0-9] && "${d##*.}" =~ [A-Za-z] ]] && break; rmdir "$d"; done
echo "workdir $d/sd"; echo "log /var/folders/zz/abc_123xyz/T/tmp.${d##*.}/x"; rm -rf "$d"; exit 0
FIX
cat > "$T/tmpcounter-selftest.sh" <<'FIX'
#!/usr/bin/env bash
# a real changing value (a 6-digit counter) inside a similar-looking temp path: must stay visible
f="${0%/*}/tmpcounter.count"; c=$(cat "$f" 2>/dev/null || echo 0); echo $((c + 1)) > "$f"
echo "workdir ${0%/*}/tmp/st.10000$c/sd"; echo "step ${0%/*}/tmp/run-$c"; exit 0
FIX
cat > "$T/mktemptime-selftest.sh" <<'FIX'
#!/usr/bin/env bash
# a random-looking temp suffix that ENDS in digits + "s" (as one in ~400 real mktemp names does): strip_timings must not eat part of it
f="${0%/*}/mktemptime.count"; c=$(cat "$f" 2>/dev/null || echo 0); echo $((c + 1)) > "$f"
l=(a b c d e f g h); echo "workdir ${0%/*}/tmp/fz.Qx7L${l[c]}43s/sd"; exit 0
FIX
fix() { rm -f "$T"/*.count; }

# run <subject> <tsv> <args...>: the verdict word of the first output line, then rc
verdict() { fix; bash "$1" -n "$2" --tsv "$T/o.tsv" "$3" 2>/dev/null | awk 'NR==1 {print $1}'; }
vrc() { fix; bash "$1" -n 5 "$2" >/dev/null 2>&1; echo $?; }
refusal() { bash "$1" "${@:2}" >/dev/null 2>"$T/err"; echo "$? $(grep -c 'stability-run:' "$T/err")"; }

battery() { # <subject> <label>: the cases every subject is judged by; echoes the failures as a count of mismatches
  local s="$1" bad=0
  [[ "$(verdict "$s" 5 "$T/stable-selftest.sh")" == STABLE ]] || bad=$((bad + 1))
  [[ "$(verdict "$s" 5 "$T/flaky-selftest.sh")" == FLAKY ]] || bad=$((bad + 1))
  [[ "$(verdict "$s" 5 "$T/nondet-selftest.sh")" == NONDETERMINISTIC ]] || bad=$((bad + 1))
  [[ "$(verdict "$s" 5 "$T/timed-selftest.sh")" == STABLE ]] || bad=$((bad + 1))
  [[ "$(verdict "$s" 5 "$T/mktemp-selftest.sh")" == STABLE ]] || bad=$((bad + 1))
  [[ "$(verdict "$s" 5 "$T/mktemptime-selftest.sh")" == STABLE ]] || bad=$((bad + 1))
  [[ "$(verdict "$s" 5 "$T/tmpcounter-selftest.sh")" == NONDETERMINISTIC ]] || bad=$((bad + 1))
  [[ "$(vrc "$s" "$T/flaky-selftest.sh")" == 1 ]] || bad=$((bad + 1))
  [[ "$(vrc "$s" "$T/stable-selftest.sh")" == 0 ]] || bad=$((bad + 1))
  [[ "$(vrc "$s" "$T/nondet-selftest.sh")" == 0 ]] || bad=$((bad + 1))
  [[ "$(refusal "$s" -n 1 "$T/stable-selftest.sh")" == "2 1" ]] || bad=$((bad + 1))
  [[ "$(refusal "$s" -n 5)" == "2 1" ]] || bad=$((bad + 1))
  echo "$bad"
}

check "stable fixture -> STABLE" STABLE "$(verdict "$sub" 5 "$T/stable-selftest.sh")"
check "flaky fixture (rc alternates) -> FLAKY" FLAKY "$(verdict "$sub" 5 "$T/flaky-selftest.sh")"
check "nondeterministic fixture (rc constant, output varies) -> NONDETERMINISTIC" NONDETERMINISTIC "$(verdict "$sub" 5 "$T/nondet-selftest.sh")"
check "timing-only variation is stripped -> STABLE" STABLE "$(verdict "$sub" 5 "$T/timed-selftest.sh")"
check "random mktemp path in the output is masked -> STABLE" STABLE "$(verdict "$sub" 5 "$T/mktemp-selftest.sh")"
check "a random temp suffix ending in digits+s is masked before timings are stripped -> STABLE" STABLE "$(verdict "$sub" 5 "$T/mktemptime-selftest.sh")"
check "a counter inside a similar-looking temp path stays visible -> NONDETERMINISTIC" NONDETERMINISTIC "$(verdict "$sub" 5 "$T/tmpcounter-selftest.sh")"
check "exit non-zero when a selftest is FLAKY" 1 "$(vrc "$sub" "$T/flaky-selftest.sh")"
check "exit 0 over a stable selftest" 0 "$(vrc "$sub" "$T/stable-selftest.sh")"
check "exit 0 over a NONDETERMINISTIC-only selftest (not a flake)" 0 "$(vrc "$sub" "$T/nondet-selftest.sh")"
check "N=1 refused (exit 2, one message)" "2 1" "$(refusal "$sub" -n 1 "$T/stable-selftest.sh")"
check "N=0 refused" "2 1" "$(refusal "$sub" -n 0 "$T/stable-selftest.sh")"
check "N=abc refused" "2 1" "$(refusal "$sub" -n abc "$T/stable-selftest.sh")"
check "empty list refused (exit 2, one message)" "2 1" "$(refusal "$sub" -n 5)"
check "missing selftest refused" "2 1" "$(refusal "$sub" "$T/nope.sh")"
fix; bash "$sub" -n 3 --tsv "$T/m.tsv" "$T/stable-selftest.sh" "$T/flaky-selftest.sh" "$T/nondet-selftest.sh" >/dev/null 2>&1
check "TSV: header plus one row per selftest" 4 "$(wc -l < "$T/m.tsv" | tr -d ' ')"
check "TSV: every row has 6 tab-separated fields" 6 "$(awk -F'\t' '{print NF}' "$T/m.tsv" | sort -u | tr '\n' ' ' | tr -d ' ')"
check "TSV: the flaky row records alternating rcs 0,1,0" "0,1,0" "$(awk -F'\t' '$3 == "FLAKY" {print $4}' "$T/m.tsv")"
check "default N is 5 (the flaky fixture's counter reaches 5)" 5 "$( fix; bash "$sub" "$T/flaky-selftest.sh" >/dev/null 2>&1; cat "$T/flaky.count")"
check "no retry: N=4 runs the fixture exactly 4 times" 4 "$( fix; bash "$sub" -n 4 "$T/flaky-selftest.sh" >/dev/null 2>&1; cat "$T/flaky.count")"
check "the unmutated subject passes its own battery" 0 "$(battery "$sub")"

# mutations: one per branch; each must make the battery see a mismatch (RED), and the sed must really change the file
mut() { # <name> <sed expr> : echoes the battery mismatch count of the mutated subject, or NOCHANGE
  sed -E -e "$2" "$sub" > "$T/mut-$1.sh"; cmp -s "$sub" "$T/mut-$1.sh" && { echo NOCHANGE; return; }
  battery "$T/mut-$1.sh"
}
red() { [[ "$1" =~ ^[0-9]+$ && "$1" -gt 0 ]] && echo RED || echo "NOT-RED($1)"; }
check "mutation FLAKY branch (rc variation ignored) -> RED" RED "$(red "$(mut flaky 's/\(\( nrc > 1 \)\)/(( nrc > 99 ))/')")"
check "mutation NONDETERMINISTIC branch (hash variation ignored) -> RED" RED "$(red "$(mut nondet 's/\(\( nh > 1 \)\)/(( nh > 99 ))/')")"
check "mutation STABLE branch (default verdict wrong) -> RED" RED "$(red "$(mut stable 's/else v=STABLE/else v=NONDETERMINISTIC/')")"
check "mutation exit code (FLAKY does not fail the run) -> RED" RED "$(red "$(mut exit 's/^\(\( flaky == 0 \)\)$/true/')")"
check "mutation N<2 refusal removed -> RED" RED "$(red "$(mut nmin 's/\(\( n >= 2 \)\)/true/')")"
# the empty list is refused twice (up front, and by the zero-runs guard); the mutant removes both, or it would be equivalent
check "mutation empty-list refusals removed -> RED" RED "$(red "$(mut empty 's/\(\( \$# >= 1 \)\)/true/; s/\(\( runs > 0 \)\)/true/')")"
check "mutation timing normalisation removed -> RED" RED "$(red "$(mut norm 's/^    -e .s\/\[0-9\]\+.*$//; s/^  sed -E \\$/  cat #/')")"
# shellcheck disable=SC2016  # the sed expression is literal on purpose
check "mutation temp-suffix mask removed -> RED" RED "$(red "$(mut mask 's/perl -pe "\$MASK"/cat/')")"
# the mutant must be RED on the mktemp fixture itself, not only somewhere in the battery
# shellcheck disable=SC2016  # the sed expression is literal on purpose
check "mask removed: the mktemp fixture turns NONDETERMINISTIC" NONDETERMINISTIC "$(sed -E 's/perl -pe "\$MASK"/cat/' "$sub" > "$T/mut-m2.sh"; verdict "$T/mut-m2.sh" 5 "$T/mktemp-selftest.sh")"

echo "$CASES cases, $FAILED failed"
[[ $FAILED -eq 0 ]]
