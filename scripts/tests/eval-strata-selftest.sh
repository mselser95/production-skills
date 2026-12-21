#!/usr/bin/env bash
# eval-strata-selftest.sh -- proves the stratified prereg decision of benchmarks/eval/report.py (p555): a preregistration whose rows span several
# languages is REFUSED unless it declares `strata: language`; with it (and decision_rule mh-above-zero) report.py groups the paired units by language,
# prints each language's paired 2x2 and effect, and computes ONE decision from a Mantel-Haenszel-style stratified McNemar (report.py mh_paired()).
# Cases: the unstratified mixed-language refusal, the stratified decision (ADOPT / REJECT / NO DECISION), a hand-computed CMH example
# (strata (8,2) and (5,3): B=13, C=5, D=18, chi2=64/18=3.5556, exact p=25232/262144=0.0963), single stratum == plain McNemar
# (sequential_mcnemar.pvalue), and the parse rules (strata needs mh-above-zero, mh-above-zero needs contrast arm, strata only `language`).
# Mutations (copies of the harness): MUT:refuse-gone (the language refusal dropped), MUT:strata-ignored (strata never honoured -> the stratified
# run is refused), MUT:chi2 (the chi2 denominator D -> D+1), MUT:onesided (exact p not doubled), MUT:sign (ADOPT/REJECT direction swapped): each must go RED.
# Hermetic: synthetic rows and a throwaway corpus; no model, no network. Final line "<N> ok, <M> failed". Exit 0 | 1 | 2.
# provenance: candidate (ttl 2027-06-30) -- pinning: false; hand-computed values on a synthetic fixture (see the comments at the fixture)
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
E="$here/benchmarks/eval"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/eval-strata.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
want() { # <name> <want rc> <got rc> <text> [<needle>]
  if [[ "$2" == "$3" && ( -z "${5:-}" || "$4" == *"$5"* ) ]]; then pass "$1"; else fail "$1" "rc=$3 want $2 ${5:+needle '$5'} out: $(head -c 300 <<<"${4:-}")"; fi
}
unset CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY CODEX_API_KEY OPENAI_API_KEY 2>/dev/null || true
mkdir -p "$tmp/home"; export HOME="$tmp/home"
: >"$tmp/invalid.tsv"; export EVAL_INVALID_REGISTRY="$tmp/invalid.tsv"

# the corpus: x1 x2 are go tasks, y1 y2 rust tasks (task.json carries the language), each with its two controls and a trivial grader
CO="$tmp/corpus"
mkdir -p "$CO/prod-spec/_lib"; printf '# helper\n' >"$CO/prod-spec/_lib/g.py"
for t in x1:go x2:go y1:rust y2:rust; do
  id="${t%%:*}"; lg="${t##*:}"; d="$CO/prod-spec/$id"; mkdir -p "$d/controls"
  printf '{"id": "%s", "skill": "prod-spec", "kind": "plan", "language": "%s", "split": "dev", "prompt": "p", "agent_mode": "read-only", "timeout_s": 60, "max_budget_usd": 1.0}\n' "$id" "$lg" >"$d/task.json"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$d/grade.sh"; echo GOOD >"$d/controls/positive.md"; echo BAD >"$d/controls/negative.md"
done
PR="python3 -I -B $E/lib/prereg.py"
mkp() { # <out> <rule> <strata|-> <contrast> <tasks...>
  local out="$1" rule="$2" st="$3" ct="$4"; shift 4
  $PR template "$CO" "skill beats bare" arm 4 claude 2026-12-21 "$@" >"$out"
  python3 -I -B - "$out" "$rule" "$st" "$ct" <<'PY'
import sys
p, rule, st, ct = sys.argv[1:5]
s = open(p).read().replace("decision_rule: ci-above-zero", "decision_rule: " + rule).replace("contrast: arm", "contrast: " + ct)
if st != "-":
    s = s.replace("graders:", "strata: " + st + "\ngraders:", 1)
open(p, "w").write(s)
PY
}
mkrows() { # <out> <spec>: spec = task:armskillpass/4:armbarepass/4 ... rows; paired by rep index, skill passes reps 1..s, bare passes reps (4-b+1)..4 -> see below
  python3 -I -B - "$@" <<'PY'
import json, sys
out = sys.argv[1]
lang = {"x1": "go", "x2": "go", "y1": "rust", "y2": "rust"}
# spec task:b:c = b pairs (skill pass, bare fail), c pairs (skill fail, bare pass), the rest ties (both pass); n = 4 reps
with open(out, "w") as f:
    for spec in sys.argv[2:]:
        t, b, c = spec.split(":"); b, c = int(b), int(c)
        for rep in range(4):
            sk, ba = (1, 0) if rep < b else (0, 1) if rep < b + c else (1, 1)
            for arm, v in (("skill", sk), ("bare", ba)):
                f.write(json.dumps({"skill": "prod-spec", "task": t, "host": "claude", "model": "m", "sandbox": "seatbelt", "split": "dev", "language": lang[t],
                                    "kind": "plan", "arm": arm, "rep": rep + 1, "pass": bool(v), "exit": 0, "error": None, "timed_out": False,
                                    "metrics": {"behaviour_pass": bool(v), "format_pass": True, "checks": {}}}) + "\n")
PY
}
run() { # <E dir> <results> <prereg>
  python3 -I -B "$1/report.py" "$2" --prereg "$3" --corpus "$CO" 2>&1
}
T4="prod-spec/x1 prod-spec/x2 prod-spec/y1 prod-spec/y2"
# shellcheck disable=SC2086
mkp "$tmp/plain.yaml" ci-above-zero - arm $T4
# shellcheck disable=SC2086
mkp "$tmp/mh.yaml" mh-above-zero language arm $T4
# ADOPT fixture: go b=4+4, c=0; rust b=4+3, c=0+1 -> B=15 C=1 D=16, exact p = 2*(1+16)/65536 = 0.00052
mkrows "$tmp/adopt.jsonl" x1:4:0 x2:4:0 y1:4:0 y2:3:1
mkrows "$tmp/reject.jsonl" x1:0:4 x2:0:4 y1:0:4 y2:1:3
mkrows "$tmp/nodec.jsonl" x1:1:1 x2:1:1 y1:1:1 y2:1:1

out="$(run "$E" "$tmp/adopt.jsonl" "$tmp/plain.yaml")"; rc=$?
want "mixed-language prereg WITHOUT strata is refused (exit 3, as before)" 3 "$rc" "$out" "span several language values"
out="$(run "$E" "$tmp/adopt.jsonl" "$tmp/mh.yaml")"; rc=$?
want "with strata: language the same rows decide" 0 "$rc" "$out" "decision: ADOPT"
[[ "$out" == *"stratum language=go: pairs 8"*"go-only"* || "$out" == *"stratum language=go: pairs 8"* ]] && pass "per-language paired 2x2 and effect are reported (go)" || fail "go stratum line" "$out"
want "the rust stratum carries its own discordant counts" 0 "$rc" "$out" "stratum language=rust: pairs 8  paired 2x2 (skill,bare): both-pass 0, skill-only 7, bare-only 1, both-fail 0  effect skill - bare = +75.0 pp"
want "ONE combined decision: B=15 C=1 exact p 0.0005" 0 "$rc" "$out" "skill-only 15 vs bare-only 1"
want "exact p printed" 0 "$rc" "$out" "exact p 0.0005"
out="$(run "$E" "$tmp/reject.jsonl" "$tmp/mh.yaml")"; rc=$?
want "stratified: the mirror image is REJECT" 0 "$rc" "$out" "decision: REJECT"
out="$(run "$E" "$tmp/nodec.jsonl" "$tmp/mh.yaml")"; rc=$?
want "stratified: balanced discordance is NO DECISION" 0 "$rc" "$out" "decision: NO DECISION"
# mixed model stays refused even with strata
python3 -I -B - "$tmp/adopt.jsonl" "$tmp/adopt-model.jsonl" <<'PY'
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1])]
rows[0]["model"] = "other"
open(sys.argv[2], "w").write("\n".join(json.dumps(r) for r in rows) + "\n")
PY
out="$(run "$E" "$tmp/adopt-model.jsonl" "$tmp/mh.yaml")"; rc=$?
want "the model refusal is unchanged under strata" 3 "$rc" "$out" "several model values"
python3 -I -B - "$tmp/adopt.jsonl" "$tmp/adopt-sb.jsonl" <<'PY'
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1])]
rows[0]["sandbox"] = "off"
open(sys.argv[2], "w").write("\n".join(json.dumps(r) for r in rows) + "\n")
PY
out="$(run "$E" "$tmp/adopt-sb.jsonl" "$tmp/mh.yaml")"; rc=$?
want "the sandbox refusal is unchanged under strata" 3 "$rc" "$out" "several sandbox values"

# parse rules
# shellcheck disable=SC2086
mkp "$tmp/badst.yaml" mh-above-zero model arm $T4; out="$($PR check "$tmp/badst.yaml" --corpus "$CO" 2>&1)"; rc=$?
want "strata: only language is allowed" 3 "$rc" "$out" "strata must be one of language"
# shellcheck disable=SC2086
mkp "$tmp/stci.yaml" ci-above-zero language arm $T4; out="$($PR check "$tmp/stci.yaml" --corpus "$CO" 2>&1)"; rc=$?
want "strata needs decision_rule mh-above-zero" 3 "$rc" "$out" "strata needs decision_rule mh-above-zero"
# shellcheck disable=SC2086
mkp "$tmp/mhnost.yaml" mh-above-zero - arm $T4; out="$($PR check "$tmp/mhnost.yaml" --corpus "$CO" 2>&1)"; rc=$?
want "mh-above-zero without strata parses" 0 "$rc" "$out" "prereg: ok"
out="$(run "$E" "$tmp/adopt.jsonl" "$tmp/mhnost.yaml")"; rc=$?
want "mh-above-zero WITHOUT strata still refuses mixed languages" 3 "$rc" "$out" "span several language values"
# shellcheck disable=SC2086
mkp "$tmp/mhpx.yaml" mh-above-zero language pressure_x_arm $T4; out="$($PR check "$tmp/mhpx.yaml" --corpus "$CO" 2>&1)"; rc=$?
want "mh-above-zero needs contrast arm" 3 "$rc" "$out" "contrast arm only"

# the statistic itself: hand-computed CMH example and single stratum == plain McNemar
cat >"$tmp/mh.py" <<'PY'
import importlib.util, math, sys
from fractions import Fraction
from math import comb
def load(path, name):
    sp = importlib.util.spec_from_file_location(name, path); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m); return m
R = load(sys.argv[1] + "/report.py", "report_under_test")
S = load(sys.argv[1] + "/sequential_mcnemar.py", "seq")
B, C, D, chi2, pchi, pex = R.mh_paired({"a": (8, 2), "b": (5, 3)})
# by hand: B=13 C=5 D=18; chi2=(13-5)^2/18=64/18; exact p = 2*(1+18+153+816+3060+8568)/2^18 = 25232/262144; p_chi = erfc(sqrt(32/18))
assert (B, C, D) == (13, 5, 18), (B, C, D)
print("cmh chi2=%.4f exact=%.6f" % (chi2, pex))
assert abs(chi2 - 64 / 18) < 1e-12 and abs(pex - 25232 / 262144) < 1e-12 and abs(pchi - math.erfc(math.sqrt(32 / 18))) < 1e-12
bad = 0
for b in range(0, 13):
    for c in range(0, 13):
        got = R.mh_paired({"only": (b, c)})[5]
        if abs(got - S.pvalue(b, c)) > 1e-12:
            bad += 1
print("single-stratum mismatches vs sequential_mcnemar.pvalue: %d" % bad)
# pooling is invariant to the split into strata (the conditional test sums the discordant counts)
assert abs(R.mh_paired({"a": (8, 2), "b": (5, 3)})[5] - R.mh_paired({"all": (13, 5)})[5]) < 1e-12
print("D0=%r" % (R.mh_paired({"a": (0, 0)})[5],))
PY
out="$(python3 -I -B "$tmp/mh.py" "$E" 2>&1)"; rc=$?
want "hand-computed CMH example matches (chi2 3.5556, exact 25232/262144)" 0 "$rc" "$out" "cmh chi2=3.5556 exact=0.096252"
want "a single stratum equals plain McNemar for every (b, c) in 0..12" 0 "$rc" "$out" "mismatches vs sequential_mcnemar.pvalue: 0"
want "no discordant pair: p = 1" 0 "$rc" "$out" "D0=1.0"

# mutations: copies of the harness; each rule removed must turn its case RED
mut() { # <name> <file> <python-regexless old> <new>
  local m="$tmp/m-$1"; mkdir -p "$m"; cp -R "$E/lib" "$E/report.py" "$E/sequential_mcnemar.py" "$m/"
  python3 -I -B - "$m/$2" "$3" "$4" <<'PY'
import sys
p, old, new = sys.argv[1:4]
s = open(p).read()
assert old in s, "mutation anchor missing: " + old
open(p, "w").write(s.replace(old, new, 1))
PY
}
mut refuse-gone report.py '(() if stratified else ("language",))' '()'
out="$(run "$tmp/m-refuse-gone" "$tmp/adopt.jsonl" "$tmp/plain.yaml")"; rc=$?
[[ "$rc" != 3 && "$out" != *"span several language"* ]] && pass "MUT:refuse-gone -> the unstratified refusal case goes RED (rc $rc)" || fail "MUT:refuse-gone stayed green" "$out"
mut strata-ignored report.py 'stratified = d.get("strata") == "language"' 'stratified = False'
out="$(run "$tmp/m-strata-ignored" "$tmp/adopt.jsonl" "$tmp/mh.yaml")"; rc=$?
[[ "$rc" == 3 ]] && pass "MUT:strata-ignored -> the stratified decision case goes RED (rc $rc)" || fail "MUT:strata-ignored stayed green" "$out"
mut chi2 report.py 'chi2 = (B - C) ** 2 / D' 'chi2 = (B - C) ** 2 / (D + 1)'
out="$(python3 -I -B "$tmp/mh.py" "$tmp/m-chi2" 2>&1)"; rc=$?
[[ "$rc" != 0 ]] && pass "MUT:chi2 -> the hand-computed CMH case goes RED" || fail "MUT:chi2 stayed green" "$out"
mut onesided report.py 'p_exact = min(1.0, 2.0 * sum' 'p_exact = min(1.0, 1.0 * sum'
out="$(python3 -I -B "$tmp/mh.py" "$tmp/m-onesided" 2>&1)"; rc=$?
[[ "$rc" != 0 ]] && pass "MUT:onesided -> the single-stratum == McNemar case goes RED" || fail "MUT:onesided stayed green" "$out"
mut sign report.py '"ADOPT" if p_ex <= 0.05 and B > C else "REJECT" if p_ex <= 0.05 and C > B' '"ADOPT" if p_ex <= 0.05 and B < C else "REJECT" if p_ex <= 0.05 and C < B'
out="$(run "$tmp/m-sign" "$tmp/adopt.jsonl" "$tmp/mh.yaml")"; rc=$?
[[ "$out" != *"decision: ADOPT"* ]] && pass "MUT:sign -> the ADOPT case goes RED" || fail "MUT:sign stayed green" "$out"

echo "$ok ok, $bad failed"
[[ "$bad" == 0 ]]
