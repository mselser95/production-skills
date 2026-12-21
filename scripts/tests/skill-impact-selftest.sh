#!/usr/bin/env bash
# skill-impact-selftest.sh -- scripts/skill-impact-check.py, the gate over benchmarks/skill-impact.tsv (append-only ledger of skill A/B
# decisions). Fixtures: a clean ledger passes; a row edited, a row removed, a wrong Wilson CI, a missing source, an unknown decision,
# a bad field count, k > n and a changed header each go RED; appended rows pass; the CUT rule (>= 2 INCONCLUSIVE/REJECT, no held-out
# KEEP) selects the right skills; the real ledger is clean; and one mutant per rule (the rule removed from a copy of the checker)
# must let its fixture through.
# Why: a ledger of rejected skill changes is evidence only while nobody can quietly edit or drop a row.
# Exit: 0 all ok - 1 a case failed - 2 cannot run. Final line: "<N> ok, <M> failed".
# derived-from: the checker header (schema, math, sources, append-only) -- candidate, pinning: false, ttl: 2027-06-30
set -uo pipefail
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid  # CI has no git identity
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
chk="$here/scripts/skill-impact-check.py"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/skill-impact.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
ok=0; bad=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
want() { # <name> <want rc> <got rc> <text> [<needle>]
  if [[ "$2" == "$3" && ( -z "${5:-}" || "$4" == *"$5"* ) ]]; then pass "$1"; else fail "$1" "rc=$3 want $2 ${5:+needle '$5'} out: $(head -c 200 <<<"${4:-}")"; fi
}
TAB=$'\t'
H="date${TAB}skill${TAB}change${TAB}host${TAB}taskset${TAB}test_arm${TAB}test_k${TAB}test_n${TAB}test_lo${TAB}test_hi${TAB}base_arm${TAB}base_k${TAB}base_n${TAB}base_lo${TAB}base_hi${TAB}cost_usd${TAB}decision${TAB}source"
# Wilson 95 %: 3/3 = [0.438, 1.000]; 0/3 = [0.000, 0.562]; 2/3 = [0.208, 0.939]; 1/3 = [0.061, 0.792]
r33="2026-12-11${TAB}prod-x${TAB}c1${TAB}codex${TAB}held-out${TAB}skill${TAB}3${TAB}3${TAB}0.438${TAB}1.000${TAB}bare${TAB}0${TAB}3${TAB}0.000${TAB}0.562${TAB}n/a${TAB}INCONCLUSIVE${TAB}src.md"
r23="2026-12-12${TAB}prod-y${TAB}c2${TAB}codex${TAB}dev${TAB}skill${TAB}2${TAB}3${TAB}0.208${TAB}0.939${TAB}bare${TAB}1${TAB}3${TAB}0.061${TAB}0.792${TAB}1.50${TAB}KEEP${TAB}src.md"
mk() { rm -rf "$tmp/t"; mkdir -p "$tmp/t/benchmarks"; echo "x" >"$tmp/t/src.md"
  printf '# ledger\n%s\n%s\n%s\n' "$H" "$r33" "$r23" >"$tmp/t/benchmarks/skill-impact.tsv"; }
commit() { git -C "$tmp/t" init -q 2>/dev/null; git -C "$tmp/t" add -A; git -C "$tmp/t" commit -qm base; }
L() { echo "$tmp/t/benchmarks/skill-impact.tsv"; }
run() { local p="$1"; shift; out="$(python3 -I -B "$p" --root "$tmp/t" "$@" 2>&1)"; rc=$?; }
sedi() { sed -e "$1" "$(L)" >"$tmp/o" && cp "$tmp/o" "$(L)"; }

# ---- clean
mk; run "$chk"; want "clean ledger: 0 findings" 0 "$rc" "$out" "0 findings"
mk; commit; run "$chk" --base HEAD; want "committed ledger, unchanged: append-only ok" 0 "$rc" "$out" "append-only vs base"
mk; commit; printf '%s\n' "$r33" >>"$(L)"; run "$chk" --base HEAD; want "a row appended passes" 0 "$rc" "$out" "0 findings"

# ---- append-only
mk; commit; sedi 's/KEEP/REJECT/'; run "$chk" --base HEAD; want "a row edited (decision) is RED" 1 "$rc" "$out" "was edited"
mk; commit; sedi 's/c1/c1-renamed/'; run "$chk" --base HEAD; want "a row edited (change text) is RED" 1 "$rc" "$out" "was edited"
mk; commit; sedi '/prod-y/d'; run "$chk" --base HEAD; want "the last row removed is RED" 1 "$rc" "$out" "was removed"
mk; commit; sedi '/prod-x/d'; run "$chk" --base HEAD; want "a middle row removed is RED" 1 "$rc" "$out" "append-only"
mk; commit; sedi '1d'; run "$chk" --base HEAD; want "the comment line dropped is RED" 1 "$rc" "$out" "append-only"
mk; commit; { sed -n 1p "$(L)"; sed -n 3,4p "$(L)"; sed -n 2p "$(L)"; } >"$tmp/o"; cp "$tmp/o" "$(L)"; run "$chk" --base HEAD; want "rows reordered is RED" 1 "$rc" "$out" "append-only"

# ---- schema and math
mk; sedi 's/0\.438/0.600/'; run "$chk"; want "a wrong Wilson bound is RED" 1 "$rc" "$out" "Wilson"
mk; sedi 's/0\.939/0.990/'; run "$chk"; want "a wrong upper bound is RED" 1 "$rc" "$out" "Wilson"
mk; sedi 's/0\.562/0.570/'; run "$chk"; want "a bound off by 0.008 is RED" 1 "$rc" "$out" "Wilson"
mk; sedi 's/0\.562/0.563/'; run "$chk"; want "a bound off by 0.001 (rounding) passes" 0 "$rc" "$out" "0 findings"
mk; sedi 's/src\.md/gone.md/'; run "$chk"; want "a missing source is RED" 1 "$rc" "$out" "not a file"
mk; sedi 's#src\.md#../etc/passwd#'; run "$chk"; want "a source escaping the repo is RED" 1 "$rc" "$out" "not a file"
mk; sedi 's/src\.md/src.md#anchor/'; run "$chk"; want "a source with an anchor is read by its path" 0 "$rc" "$out" "0 findings"
mk; sedi 's/KEEP/MAYBE/'; run "$chk"; want "an unknown decision is RED" 1 "$rc" "$out" "decision"
mk; sedi 's/KEEP/keep/'; run "$chk"; want "a lower-case decision is RED" 1 "$rc" "$out" "decision"
mk; sedi 's/prod-x/spec/'; run "$chk"; want "a skill that is not prod-* or ALL is RED" 1 "$rc" "$out" "skill"
mk; sedi 's/held-out/heldout/'; run "$chk"; want "an unknown taskset is RED" 1 "$rc" "$out" "taskset"
mk; sedi 's/2026-12-11/11-12-2026/'; run "$chk"; want "a bad date is RED" 1 "$rc" "$out" "date"
mk; sedi 's/1\.50/abc/'; run "$chk"; want "a non-numeric cost is RED" 1 "$rc" "$out" "cost_usd"
mk; sedi "s/${TAB}3${TAB}3${TAB}0.438/${TAB}4${TAB}3${TAB}0.438/"; run "$chk"; want "k > n is RED" 1 "$rc" "$out" "0 <= k <= n"
mk; sedi "s/src\\.md\$/src.md${TAB}extra/"; run "$chk"; want "a 19th field is RED" 1 "$rc" "$out" "fields"
mk; sedi 's/^date/day/'; run "$chk"; want "a changed header is RED" 1 "$rc" "$out" "header"
mk; sedi 's/0\.438/1.500/'; run "$chk"; want "an interval outside [0,1] is RED" 1 "$rc" "$out" "interval"
mk; rm "$(L)"; run "$chk"; want "a missing ledger is rc 2" 2 "$rc" "$out" "missing"

# ---- the CUT rule
mk; printf '%s\n' "${r33//prod-x/prod-z}" "${r33//prod-x/prod-z}" >>"$(L)"; run "$chk" --candidates
want "two INCONCLUSIVE rows, no KEEP: a candidate" 0 "$rc" "$out" "CUT-CANDIDATE prod-z (2"
mk; printf '%s\n' "${r33//prod-x/prod-z}" "${r33//prod-x/prod-z}" "${r23//prod-y/prod-z}" >>"$(L)"; run "$chk" --candidates
[[ "$out" == *"CUT-CANDIDATE prod-z"* ]] && pass "a dev KEEP does not save a skill" || fail "a dev KEEP does not save a skill" "$out"
k_ho="${r23//prod-y/prod-z}"; k_ho="${k_ho/${TAB}dev${TAB}/${TAB}held-out${TAB}}"
mk; printf '%s\n' "${r33//prod-x/prod-z}" "${r33//prod-x/prod-z}" "$k_ho" >>"$(L)"; run "$chk" --candidates
[[ "$out" != *"CUT-CANDIDATE prod-z"* ]] && pass "a held-out KEEP saves the skill" || fail "a held-out KEEP saves the skill" "$out"
mk; printf '%s\n' "${r33//prod-x/prod-z}" >>"$(L)"; run "$chk" --candidates
[[ "$out" != *"CUT-CANDIDATE prod-z"* ]] && pass "one INCONCLUSIVE row is not enough" || fail "one INCONCLUSIVE row is not enough" "$out"
mk; printf '%s\n' "${r33//prod-x/ALL}" "${r33//prod-x/ALL}" >>"$(L)"; run "$chk" --candidates
[[ "$out" != *"CUT-CANDIDATE ALL"* ]] && pass "pooled ALL rows are never candidates" || fail "pooled ALL rows are never candidates" "$out"

# ---- the real ledger
run "$chk" --root "$here"; want "the repo's ledger is clean" 0 "$rc" "$out" "0 findings"

# ---- one mutant per rule: the rule removed from a copy of the checker must let its RED fixture through
mutant() { # <name> <sed expr> <fixture sed> <fixture needs git base 0|1>
  mk; [[ "$4" == 1 ]] && commit; sedi "$3"
  run "$chk" --base HEAD; local orig=$rc
  sed -e "$2" "$chk" >"$tmp/mut.py"
  out="$(python3 -I -B "$tmp/mut.py" --root "$tmp/t" --base HEAD 2>&1)"; local m=$?
  mo=$ok
  if [[ "$orig" == 1 && "$m" == 0 ]]; then pass "mutant $1: original RED, mutant GREEN"; else fail "mutant $1" "original rc=$orig mutant rc=$m"; fi
  if [[ $ok -gt $mo ]]; then echo "MUTATION-RED: $1"; fi
}
mutant "edit-check" 's/if cur\[j\] != bl:/if False:/' 's/KEEP/REJECT/' 1
mutant "remove-check" 's/finds.append("append-only: base line %d was removed" % (j + 1))/pass/' '/prod-y/d' 1
mutant "wilson-tolerance" 's/^TOL = 0.002/TOL = 9.0/' 's/0\.438/0.600/' 0
mutant "source-exists" 's/not os.path.isfile(os.path.join(root, path))/False/' 's/src\.md/gone.md/' 0
mutant "decision-enum" 's/r\["decision"\] not in DECISIONS/False/' 's/KEEP/MAYBE/' 0
mutant "k-le-n" 's/not 0 <= k <= n/False/;s/wl, wh = wilson(k, n)/wl, wh = lo, hi/' "s/${TAB}3${TAB}3${TAB}0.438/${TAB}4${TAB}3${TAB}0.438/" 0

echo "$ok ok, $bad failed"
[[ $bad -eq 0 ]]
