#!/usr/bin/env bash
# prepush-blind-suite-selftest.sh -- the pre-push guard (and so land-lock.sh --refresh, whose stale list is the guard's `--list-stale`) selects every suite
# whose inputs the pushed diff touches: a file named in a MEASURED suite's suite-inputs row selects it, and a suite whose row is the unmeasured `.` with no guard-only
# row in prepush-extra-inputs.tsv (a BLIND suite: pinned-tool-lint-selftest, p538) is selected by any change instead of by none. The fixture is a scratch repo with the REAL guard
# and three tiny tables; GUARD=<file> swaps the guard (the mutation proof below drops the blind-suite rule and must turn the case RED).
# provenance: candidate; ttl: 2027-03-21; pinning: true
# Exit: 0 all cases ok - 1 a case failed - 2 cannot run.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
guard="${GUARD:-$root/scripts/prepush-guard.sh}"
[[ -f "$guard" ]] || { echo "FAIL: no guard at $guard" >&2; exit 2; }
for v in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p'); do case "$v" in GIT_EDITOR|GIT_PAGER|GIT_SSH|GIT_SSH_COMMAND|GIT_ASKPASS|GIT_TERMINAL_PROMPT|GIT_CONFIG_COUNT|GIT_CONFIG_KEY_*|GIT_CONFIG_VALUE_*) ;; *) unset "$v" ;; esac; done
unset PREPUSH_HEAVY PREPUSH_SUITE_BUDGET PREPUSH_WALL_BUDGET PREPUSH_IN_WT
T="$(mktemp -d "${TMPDIR:-/tmp}/pe-blind.XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
CASES=0; FAILED=0
check() { CASES=$((CASES + 1)); if [[ "$2" == "$3" ]]; then printf '  ok   %-84s %s\n' "$1" "$3"; else printf '  FAIL %-84s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED + 1)); fi; }

A=scripts/tests/blind-selftest.sh; B=scripts/tests/extra-selftest.sh; M=scripts/tests/measured-selftest.sh
F="$T/repo"; git init -q -b master "$F" || exit 2
cd "$F" || exit 2
mkdir -p scripts/tests benchmarks notes
cp "$guard" scripts/prepush-guard.sh
for s in "$A" "$B" "$M"; do : > "$s"; done
printf '# suite\tinputs\n%s\t.\n%s\t.\n%s\tscripts/measured.sh\ttool:bash\n' "$A" "$B" "$M" > benchmarks/suite-inputs.tsv
printf '# guard-only\n%s\tdata/extra\n' "$B" > benchmarks/prepush-extra-inputs.tsv
printf '%s\t5\n%s\t5\n%s\t5\n' "$A" "$B" "$M" > benchmarks/selftest-weights.tsv
echo x > notes/n.md; echo x > scripts/measured.sh; mkdir -p data/extra scripts/other; echo x > data/extra/f; echo x > scripts/other/o.sh
git add -A && git commit -q -m base || exit 2
base=$(git rev-parse HEAD)

# plan_has <path> <suite>: commit a change to the path, plan base..HEAD with the real guard, yes/no for the suite
plan_has() {
  echo "change $RANDOM" >> "$1"; git add -A && git commit -q -m "touch $1" || { echo err; return; }
  local out; out="$(bash scripts/prepush-guard.sh --base "$base" --head HEAD --plan 2>>"$T/err")"
  if grep -qF "select	suite	$2	" <<<"$out"; then echo yes; else echo no; fi
  git reset -q --hard "$base"
}
check "a file named in a measured suite's inputs row selects that suite" yes "$(plan_has scripts/measured.sh "$M")"
check "control: a file outside every inputs row does not select the measured suite" no "$(plan_has scripts/other/o.sh "$M")"
check "a blind suite (row . and no guard-only row) is selected by a change to an unrelated script" yes "$(plan_has scripts/other/o.sh "$A")"
check "a blind suite is selected by a change to a table it may read" yes "$(plan_has benchmarks/selftest-weights.tsv "$A")"
check "control: a suite with a guard-only row keeps its row (an unrelated script does not select it)" no "$(plan_has scripts/other/o.sh "$B")"
check "a suite with a guard-only row is selected by its own input" yes "$(plan_has data/extra/f "$B")"
check "control: a notes-only push does not select the blind suite" no "$(plan_has notes/n.md "$A")"
out="$(bash scripts/prepush-guard.sh --base "$base" --head "$base" --plan 2>>"$T/err")"
if grep -qF "select	suite	" <<<"$out"; then r=yes; else r=no; fi
check "control: an empty diff selects no suite" no "$r"

# mutation proof: the guard without the blind-suite rule no longer selects the blind suite (the case above goes RED)
grep -v 'comm -23 "\$T/dot.suites" "\$T/extra.suites" > "\$T/blind.cand"' "$guard" > "$T/guard-mut.sh"
if cmp -s "$guard" "$T/guard-mut.sh"; then check "mutation: the blind-suite rule line is present in the guard under test" present absent
else
  cp scripts/prepush-guard.sh "$T/guard-real.sh"; cp "$T/guard-mut.sh" scripts/prepush-guard.sh
  check "mutation: without the blind-suite rule the blind suite is NOT selected (RED of the case above)" no "$(plan_has scripts/other/o.sh "$A")"
  cp "$T/guard-real.sh" scripts/prepush-guard.sh
fi
# ---- p538 fix: blind-only candidates never displace a suite a measured or extra row selected ------------------------------------------
# Real tables, real repo (a shared clone of HEAD), the old guard (77d2d54d, before the blind rule) against the guard under test.
OLD=77d2d54d
if ! git -C "$root" cat-file -e "$OLD:scripts/prepush-guard.sh" 2>/dev/null; then echo "FAIL: old guard $OLD not in history (need fetch-depth 0)" >&2; exit 2; fi
git -C "$root" show "$OLD:scripts/prepush-guard.sh" > "$T/old-guard.sh"
R="$T/real"; git clone -q --shared "$root" "$R" || exit 2
cd "$R" || exit 2
rbase=$(git rev-parse HEAD)
# sel_of <path> <guard>...: edit one file, commit it once, plan with each guard, print one "selected<TAB>deferred" line per guard (sorted, comma-joined)
sel_of() {
  local f="$1" g out; shift
  printf '\n# touch %s\n' "$RANDOM" >> "$f"; git commit -q -am "touch $f" || { echo err; return; }
  for g in "$@"; do
    out="$(bash "$g" --base "$rbase" --head HEAD --plan 2>>"$T/err")"
    printf '%s\t%s\n' "$(awk -F'\t' '$1=="select"&&$2=="suite"{print $3}' <<<"$out" | sort | paste -sd, -)" "$(awk -F'\t' '$1=="defer"&&$2=="suite"{print $3}' <<<"$out" | sort | paste -sd, -)"
  done
  git reset -q --hard "$rbase"
}
# subset_ok <old selected csv> <new selected csv>: yes iff every old suite is in the new selected set
subset_ok() { local o n; o=$(tr ',' '\n' <<<"$1" | sort -u); n=$(tr ',' '\n' <<<"$2" | sort -u); if ! comm -23 <(printf '%s\n' "$o") <(printf '%s\n' "$n") | grep -q .; then echo yes; else echo no; fi; }
has_all() { local want="$1" sel="$2" d="$3" w ok=yes; for w in ${want//,/ }; do grep -qxF "$w" <<<"$(tr ',' '\n' <<<"$sel")" || ok=no; grep -qxF "$w" <<<"$(tr ',' '\n' <<<"$d")" && ok=no; done; echo "$ok"; }
G1=scripts/prepush-guard.sh; G1_OLD="scripts/tests/prepush-blind-suite-selftest.sh,scripts/tests/prepush-budget-selftest.sh,scripts/tests/prepush-extra-inputs-replay-selftest.sh"
E1=scripts/evidence-record.sh; E1_OLD="_shared/probes/probe-wiring-selftest.sh,_shared/probes/skill-weight-selftest.sh,scripts/tests/evidence-record-selftest.sh,scripts/tests/evidence-shard-selftest.sh,scripts/tests/gate-cache-wiring-selftest.sh,scripts/tests/selftest-pool-selftest.sh"
R2="$(sel_of "$G1" "$T/old-guard.sh" "$guard")"; { IFS=$'\t' read -r osel _; IFS=$'\t' read -r nsel ndef; } <<<"$R2"
check "repro: the old guard selects the 3 suites for an edit to prepush-guard.sh (fixture sanity)" "$G1_OLD" "$osel"
check "edit to prepush-guard.sh: the 3 old selections stay selected and none is deferred" yes "$(has_all "$G1_OLD" "$nsel" "$ndef")"
R2="$(sel_of "$E1" "$T/old-guard.sh" "$guard")"; { IFS=$'\t' read -r osel _; IFS=$'\t' read -r nsel ndef; } <<<"$R2"
check "repro: the old guard selects the 6 suites for an edit to evidence-record.sh (fixture sanity)" "$E1_OLD" "$osel"
check "edit to evidence-record.sh: the 6 old selections stay selected and none is deferred" yes "$(has_all "$E1_OLD" "$nsel" "$ndef")"
check "the blind rule still works on the real tables: an edit to evidence-record.sh selects some blind suite beyond the old 6" yes "$([[ "$(tr ',' '\n' <<<"$nsel" | wc -l)" -gt 6 ]] && echo yes || echo no)"
# property: old selection is a subset of the new selection for 20 sampled single-file edits (every Nth tracked file, deterministic)
mapfile -t files < <(git ls-files | awk 'NR % 347 == 0' | head -20)
PROP=yes; NP=0
for f in "${files[@]}"; do
  [[ -f "$f" ]] || continue; NP=$((NP + 1))
  R2="$(sel_of "$f" "$T/old-guard.sh" "$guard")"; { IFS=$'\t' read -r o _; IFS=$'\t' read -r n _; } <<<"$R2"
  [[ "$(subset_ok "$o" "$n")" == yes ]] || { PROP=no; echo "  property broken for $f" >&2; }
done
check "property: old selection is a subset of the new one over $NP sampled single-file edits" yes "$PROP"
check "property sample is 20 edits" 20 "$NP"
# mutation: the blind suites back in tier 1 (ranked with the measured ones) displace the old selections: the repro case turns RED
sed 's|printf .2\\t%s\\t%s\\t-\\n. "\$w" "\$s"$|printf '"'"'1\\t%s\\t%s\\t-\\n'"'"' "$w" "$s"|' "$guard" > "$T/guard-t1.sh"
if cmp -s "$guard" "$T/guard-t1.sh"; then check "mutation: the tier-2 rank line is present in the guard under test" present absent
else R2="$(sel_of "$G1" "$T/guard-t1.sh")"; IFS=$'\t' read -r nsel ndef <<<"$R2"
  check "mutation: blind suites in tier 1 lose old selections (RED of the repro case)" no "$(has_all "$G1_OLD" "$nsel" "$ndef")"
fi
printf '%s cases, %s failed\n' "$CASES" "$FAILED"
[[ "$FAILED" == 0 ]]
