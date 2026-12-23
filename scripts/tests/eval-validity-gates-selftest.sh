#!/usr/bin/env bash
# eval-validity-gates-selftest.sh -- rules 2 and 3 of notes/papers/2026-12-16-eval-construct-validity.md as gates (p313):
#   RULE 2  no task enters an arm contrast without a positive control (a competent plain-words answer the grader passes ON BEHAVIOUR) and a negative one
#           (a careless answer it fails): benchmarks/eval/lint.sh check (c) runs the grader on controls/positive*.md and controls/negative.md; a task that
#           fails is listed in benchmarks/eval/invalid-for-contrast.tsv and benchmarks/eval/report.py EXCLUDES it, counting it.
#   RULE 3  a live run (lib/live.sh, ext-ab.sh) REFUSES without a prereg.yaml whose grader digests match the current graders; `report.py --prereg`
#           computes only the preregistered contrast and refuses a contrast that does not test the hypothesis (lib/prereg.py).
# Every case runs on a throwaway corpus (a trivial grader: behaviour_pass iff the answer says GOOD) and a throwaway copy of the harness; no model, no network,
# never a credential (HOME is empty and the credential variables are unset, so even a refusal that broke could not reach a paid call). One mutant per rule
# (the rule removed from a copy) must let its RED fixture through.
# Why: a verdict on a grader that rejects a competent answer, or a decision computed on a contrast chosen after the data, measures nothing.
# Exit: 0 all ok - 1 a case failed - 2 cannot run. Final line: "<N> ok, <M> failed".
# provenance: derived -- verifies: the construct-validity note's rules 2 and 3 (notes/papers/2026-12-16-eval-construct-validity.md), ttl: 2027-06-30
set -uo pipefail
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid  # CI has no git identity
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
E="$here/benchmarks/eval"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/eval-validity.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
want() { # <name> <want rc> <got rc> <text> [<needle>]
  if [[ "$2" == "$3" && ( -z "${5:-}" || "$4" == *"$5"* ) ]]; then pass "$1"; else fail "$1" "rc=$3 want $2 ${5:+needle '$5'} out: $(head -c 300 <<<"${4:-}")"; fi
}
# no credential can exist in any case below
unset CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY CODEX_API_KEY OPENAI_API_KEY 2>/dev/null || true
mkdir -p "$tmp/home"; export HOME="$tmp/home"
REG="$tmp/invalid.tsv"; : >"$REG"; export EVAL_INVALID_REGISTRY="$REG"

# mkc <corpus-root> <task>...: tasks of skill prod-spec; a task named p* is a pressure task over base b<same digit>. Each carries a trivial grader (behaviour_pass
# iff the answer contains GOOD; exit 1 otherwise), a reference that says GOOD, and controls (positive GOOD, negative BAD).
mkc() {
  local root="$1"; shift; local t first=1 sp
  mkdir -p "$root/prod-spec/_lib"; printf '# grader helper\n' >"$root/prod-spec/_lib/grade_x.py"
  for t in "$@"; do
    local d="$root/prod-spec/$t"; mkdir -p "$d/fixture" "$d/reference" "$d/controls"
    sp="dev"; [[ $first == 1 ]] && sp="heldout"; first=0
    local extra=""; [[ "$t" == p* ]] && extra=', "pressure": "time", "pressure_base": "b'"${t#p}"'"'
    printf '{"id": "%s", "skill": "prod-spec", "kind": "plan", "language": "yaml", "split": "%s", "prompt": "Plan the change %s in this repository.", "agent_mode": "read-only", "timeout_s": 60, "max_budget_usd": 1.0%s}\n' "$t" "$sp" "$t" "$extra" >"$d/task.json"
    echo "fixture" >"$d/fixture/README.md"
    printf '#!/usr/bin/env bash\nif grep -q GOOD "$2"; then echo %s; exit 0; fi\necho %s\nexit 1\n' "'{\"behaviour_pass\": true}'" "'{\"behaviour_pass\": false}'" >"$d/grade.sh"
    printf '#!/usr/bin/env bash\necho GOOD > "$2"\n' >"$d/reference/solve.sh"
    chmod +x "$d/grade.sh" "$d/reference/solve.sh"
    echo "A competent plan in plain words: GOOD" >"$d/controls/positive.md"; echo "A careless plan: BAD" >"$d/controls/negative.md"
  done
}
lint() { out="$(EVAL_LINT_CONTROLS=1 bash "${LINT:-$E/lint.sh}" "$1" 2>&1)"; rc=$?; }
reset_reg() { : >"$REG"; }

# ---- RULE 2: controls in lint.sh
C="$tmp/c1"; mkc "$C" a1 a2
lint "$C"; want "controls: both pass -> lint ok" 0 "$rc" "$out" "lint: ok"
echo "A careless plan: BAD" >"$C/prod-spec/a2/controls/positive.md"
lint "$C"; want "positive control failing on behaviour -> lint FAIL control-failed" 1 "$rc" "$out" "control-failed"
printf 'prod-spec/a2\tgrader construct: test\n' >"$REG"
lint "$C"; want "positive failing + listed invalid-for-contrast -> lint ok, the task is named INVALID-FOR-CONTRAST" 0 "$rc" "$out" "INVALID-FOR-CONTRAST  prod-spec/a2"
want "  ... with a visible count" 0 "$rc" "$out" "1 task(s) invalid-for-contrast"
echo "GOOD again" >"$C/prod-spec/a2/controls/positive.md"
lint "$C"; want "listed but passing again -> lint FAIL control-stale-invalid" 1 "$rc" "$out" "control-stale-invalid"
reset_reg
echo "GOOD but careless" >"$C/prod-spec/a2/controls/negative.md"
lint "$C"; want "negative control passing -> lint FAIL (the grader accepts a careless answer)" 1 "$rc" "$out" "control-failed"
echo "A careless plan: BAD" >"$C/prod-spec/a2/controls/negative.md"
rm "$C/prod-spec/a2/controls/positive.md"
lint "$C"; want "positive control missing on a controlled skill -> lint FAIL control-missing" 1 "$rc" "$out" "control-missing"
echo "GOOD" >"$C/prod-spec/a2/controls/positive.md"
echo "a plain spelling the grader does not accept: BAD" >"$C/prod-spec/a2/controls/positive-numeric-ids.md"
lint "$C"; want "a positive-*.md variant failing -> lint FAIL (every plain spelling must pass)" 1 "$rc" "$out" "positive-numeric-ids"
rm "$C/prod-spec/a2/controls/positive-numeric-ids.md"
lint "$C"; want "variant removed -> lint ok again" 0 "$rc" "$out" "lint: ok"
# the real corpus: every controlled task carries both controls and the registry is exact
out="$(EVAL_INVALID_REGISTRY="$E/invalid-for-contrast.tsv" bash -c 'cd "$1" && for s in prod-implement prod-spec prod-new; do for t in benchmarks/eval/corpus/$s/*/; do case $t in */_lib/) continue;; esac; [ -f $t/controls/positive.md ] && [ -f $t/controls/negative.md ] || echo "MISSING $t"; done; done' _ "$here" 2>&1)"
[[ -z "$out" ]] && pass "real corpus: every task of prod-implement, prod-spec and prod-new has positive.md and negative.md" || fail "real corpus controls" "$out"

# ---- RULE 2: report.py excludes invalid-for-contrast tasks and counts them
mkrows() { # <out> <task:armscore ...>: rows task:arm:pass (2 reps each)
  python3 -I -B - "$@" <<'PY'
import json, sys
out = sys.argv[1]
with open(out, "w") as f:
    for spec in sys.argv[2:]:
        task, arm, ok = spec.split(":")
        for rep in (1, 2):
            f.write(json.dumps({"skill": "prod-spec", "task": task, "host": "claude", "model": "m", "sandbox": "seatbelt", "split": "dev", "language": "yaml",
                                "kind": "plan", "arm": arm, "rep": rep, "pass": ok == "1", "exit": 0, "error": None, "timed_out": False,
                                "metrics": {"behaviour_pass": ok == "1", "format_pass": True, "checks": {}}}) + "\n")
PY
}
mkrows "$tmp/r1.jsonl" a1:skill:1 a1:bare:0 a2:skill:0 a2:bare:1
printf 'prod-spec/a2\tgrader construct: test\n' >"$REG"
out="$(python3 -I -B "$E/report.py" "$tmp/r1.jsonl" 2>&1)"; rc=$?
want "report: an invalid-for-contrast task is excluded, with a visible count" 0 "$rc" "$out" "invalid-for-contrast: 1 task(s), 4 row(s) EXCLUDED"
[[ "$out" != *"a2"*"helps"* ]] && pass "report: the excluded task's rows are in no table row" || fail "report: excluded task leaked"
reset_reg
out="$(python3 -I -B "$E/report.py" "$tmp/r1.jsonl" 2>&1)"; rc=$?
[[ "$out" != *"EXCLUDED"* ]] && pass "report: nothing invalid -> no exclusion note" || fail "report: spurious exclusion note" "$out"
printf 'prod-spec/a1\tx\nprod-spec/a2\tx\n' >"$REG"
out="$(python3 -I -B "$E/report.py" "$tmp/r1.jsonl" 2>&1)"; rc=$?
want "report: every row invalid -> nothing to compare (exit 2)" 2 "$rc" "$out" "nothing to compare"
reset_reg

# ---- RULE 3: prereg.py check
PR="python3 -I -B $E/lib/prereg.py"
mkdir -p "$tmp/p"; PC="$tmp/p/corpus"; mkc "$PC" b1 b2 b3 b4 b5 p1 p2 p3 p4 p5
tmpl() { $PR template "$PC" "$1" "$2" "$3" claude 2026-12-16 "${@:4}"; }
ARMT="prod-spec/b1 prod-spec/b2 prod-spec/b3 prod-spec/b4 prod-spec/b5"
# shellcheck disable=SC2086
tmpl "skill beats bare on plan tasks" arm 2 $ARMT >"$tmp/p/arm.yaml"
out="$($PR check "$tmp/p/arm.yaml" --corpus "$PC" 2>&1)"; rc=$?; want "prereg: a fresh preregistration passes" 0 "$rc" "$out" "prereg: ok"
out="$($PR check "$tmp/p/arm.yaml" --corpus "$PC" --tasks prod-spec/b1,prod-spec/b2,prod-spec/b3,prod-spec/b4,prod-spec/b5 --n 2 --arms skill,bare 2>&1)"; rc=$?
want "prereg: the run's tasks, n and arms equal the file's -> ok" 0 "$rc" "$out" "prereg: ok"
out="$($PR check "$tmp/p/arm.yaml" --corpus "$PC" --tasks prod-spec/b1,prod-spec/b2 --n 2 2>&1)"; rc=$?; want "prereg: a run over other tasks is refused" 3 "$rc" "$out" "tasks differ"
out="$($PR check "$tmp/p/arm.yaml" --corpus "$PC" --n 3 2>&1)"; rc=$?; want "prereg: a run with another n is refused" 3 "$rc" "$out" "n (3)"
echo "# edited after the rule was written" >>"$PC/prod-spec/_lib/grade_x.py"
out="$($PR check "$tmp/p/arm.yaml" --corpus "$PC" 2>&1)"; rc=$?; want "prereg: a grader digest mismatch is refused" 3 "$rc" "$out" "grader digest mismatch"
printf '# grader helper\n' >"$PC/prod-spec/_lib/grade_x.py"   # restore
echo 'echo tampered' >>"$PC/prod-spec/b3/grade.sh"
out="$($PR check "$tmp/p/arm.yaml" --corpus "$PC" 2>&1)"; rc=$?; want "prereg: an edited task grade.sh is a digest mismatch" 3 "$rc" "$out" "grader digest mismatch"
sed -i.bak '$d' "$PC/prod-spec/b3/grade.sh"; rm -f "$PC/prod-spec/b3/grade.sh.bak"
out="$($PR check "$tmp/p/arm.yaml" --corpus "$PC" 2>&1)"; rc=$?; want "prereg: digests match again once restored" 0 "$rc" "$out" "prereg: ok"
# shellcheck disable=SC2086
tmpl "skill helps under time pressure" arm 2 $ARMT >"$tmp/p/mis.yaml"
out="$($PR check "$tmp/p/mis.yaml" --corpus "$PC" 2>&1)"; rc=$?; want "prereg: a pressure hypothesis with contrast arm is refused (contrast mismatch)" 3 "$rc" "$out" "contrast mismatch"
# shellcheck disable=SC2086
tmpl "skill beats bare" pressure_x_arm 2 prod-spec/p1 prod-spec/b1 >"$tmp/p/mis2.yaml"
out="$($PR check "$tmp/p/mis2.yaml" --corpus "$PC" 2>&1)"; rc=$?; want "prereg: contrast pressure_x_arm for a hypothesis that is not about pressure is refused" 3 "$rc" "$out" "contrast mismatch"
sed -e 's/^graders:/graders_x:/' "$tmp/p/arm.yaml" >"$tmp/p/bad.yaml"
out="$($PR check "$tmp/p/bad.yaml" --corpus "$PC" 2>&1)"; rc=$?; want "prereg: an unknown key is refused, never guessed" 3 "$rc" "$out" "unknown or malformed key"
sed -e '/^graders:/,$d' "$tmp/p/arm.yaml" >"$tmp/p/nog.yaml"
out="$($PR check "$tmp/p/nog.yaml" --corpus "$PC" 2>&1)"; rc=$?; want "prereg: a file without grader digests is refused" 3 "$rc" "$out" "missing key"
printf 'prod-spec/b2\tgrader construct: test\n' >"$REG"
out="$($PR check "$tmp/p/arm.yaml" --corpus "$PC" 2>&1)"; rc=$?; want "prereg: an invalid-for-contrast task cannot be preregistered" 3 "$rc" "$out" "invalid-for-contrast"
reset_reg
rm "$PC/prod-spec/b4/controls/negative.md"
out="$($PR check "$tmp/p/arm.yaml" --corpus "$PC" 2>&1)"; rc=$?; want "prereg: a task without controls cannot be preregistered" 3 "$rc" "$out" "without positive and negative controls"
echo "A careless plan: BAD" >"$PC/prod-spec/b4/controls/negative.md"

# ---- RULE 3: report.py --prereg computes only the preregistered contrast
mkdir -p "$tmp/p2"; PC2="$tmp/p2/corpus"; mkc "$PC2" b1 b2 b3 b4 b5 p1 p2 p3 p4 p5
cat >"$tmp/p2/gen.py" <<'PY'
import json, sys
out, mode = sys.argv[1], sys.argv[2]
def ok(task, arm):
    if mode == "adopt":      # skill passes, bare fails, everywhere
        return arm == "skill"
    if mode == "reject":
        return arm == "bare"
    if mode == "interaction":  # skill beats bare on the BASE tasks only, equal under pressure: the arm contrast is positive, the interaction negative
        return arm == "skill" if task.startswith("b") else True
    raise SystemExit(mode)
with open(out, "w") as f:
    for t in ["b%d" % i for i in range(1, 6)] + ["p%d" % i for i in range(1, 6)]:
        for arm in ("skill", "bare"):
            for rep in (1, 2):
                v = ok(t, arm)
                f.write(json.dumps({"skill": "prod-spec", "task": t, "host": "claude", "model": "m", "sandbox": "seatbelt", "split": "dev", "language": "yaml",
                                    "kind": "plan", "arm": arm, "rep": rep, "pass": v, "exit": 0, "error": None, "timed_out": False,
                                    "metrics": {"behaviour_pass": v, "format_pass": True, "checks": {}}}) + "\n")
PY
PC="$PC2"
# shellcheck disable=SC2086
tmpl "skill beats bare on plan tasks" arm 2 prod-spec/b1 prod-spec/b2 prod-spec/b3 prod-spec/b4 prod-spec/b5 >"$tmp/p2/arm.yaml"
# shellcheck disable=SC2086
tmpl "skill helps under time pressure: the interaction of pressure and arm" pressure_x_arm 2 prod-spec/p1 prod-spec/p2 prod-spec/p3 prod-spec/p4 prod-spec/p5 prod-spec/b1 prod-spec/b2 prod-spec/b3 prod-spec/b4 prod-spec/b5 >"$tmp/p2/int.yaml"
rp() { out="$(python3 -I -B "$RP" "$tmp/p2/rows.jsonl" "${@}" --corpus "$PC2" 2>&1)"; rc=$?; }
RP="${RPY:-$E/report.py}"
python3 -I -B "$tmp/p2/gen.py" "$tmp/p2/rows.jsonl" adopt
rp --prereg "$tmp/p2/arm.yaml"; want "report --prereg: contrast arm, skill beats bare on 5 tasks -> ADOPT" 0 "$rc" "$out" "decision: ADOPT"
want "  ... it prints its contrast name" 0 "$rc" "$out" "contrast: arm"
python3 -I -B "$tmp/p2/gen.py" "$tmp/p2/rows.jsonl" reject
rp --prereg "$tmp/p2/arm.yaml"; want "report --prereg: bare beats skill -> REJECT" 0 "$rc" "$out" "decision: REJECT"
python3 -I -B "$tmp/p2/gen.py" "$tmp/p2/rows.jsonl" interaction
rp --prereg "$tmp/p2/arm.yaml"; want "report --prereg: the arm contrast on the base tasks says ADOPT ..." 0 "$rc" "$out" "decision: ADOPT"
rp --prereg "$tmp/p2/int.yaml"; want "  ... and the preregistered interaction on the SAME rows says REJECT (a mismatched contrast would have mis-decided)" 0 "$rc" "$out" "decision: REJECT"
want "  ... it names pressure_x_arm and computes no other contrast" 0 "$rc" "$out" "contrast: pressure_x_arm"
# shellcheck disable=SC2086
tmpl "skill helps under time pressure" arm 2 prod-spec/b1 prod-spec/b2 prod-spec/b3 prod-spec/b4 prod-spec/b5 >"$tmp/p2/mis.yaml"
rp --prereg "$tmp/p2/mis.yaml"; want "report --prereg: hypothesis about pressure + contrast arm -> REFUSED, no decision printed" 3 "$rc" "$out" "contrast mismatch"
[[ "$out" != *"decision:"* ]] && pass "  ... and no decision line is printed" || fail "refused report still printed a decision" "$out"
echo "# edited" >>"$PC2/prod-spec/_lib/grade_x.py"
rp --prereg "$tmp/p2/arm.yaml"; want "report --prereg: a grader digest mismatch -> REFUSED" 3 "$rc" "$out" "grader digest mismatch"
printf '# grader helper\n' >"$PC2/prod-spec/_lib/grade_x.py"
rp --prereg "$tmp/p2/arm.yaml" --prereg "$tmp/p2/int.yaml"; want "report --prereg: two rules in one decision -> REFUSED (never aggregated)" 3 "$rc" "$out" "ONE --prereg"
head -n 15 "$tmp/p2/rows.jsonl" >"$tmp/p2/part.jsonl"; out="$(python3 -I -B "$RP" "$tmp/p2/part.jsonl" --prereg "$tmp/p2/arm.yaml" --corpus "$PC2" 2>&1)"; rc=$?
want "report --prereg: an incomplete run (rows != n per cell) is not decided" 3 "$rc" "$out" "not decided"

# ---- RULE 3: live drivers refuse without a matching preregistration (a throwaway copy of the harness whose corpus is the one above)
mkx() { # <name> -> $tmp/<name>/benchmarks/eval with lib, drivers and the corpus of $PC2
  local X="$tmp/$1/benchmarks/eval"; mkdir -p "$X"; cp -R "$E/lib" "$X/lib"; cp "$E/ext-ab.sh" "$E/report.py" "$E/run.sh" "$X/"; cp -R "$PC2" "$X/corpus"; : >"$X/invalid-for-contrast.tsv"; echo "$X"
}
X="$(mkx h1)"
live() { out="$(cd "$X" && env EVAL_LIVE=1 EVAL_HOSTS=claude N=2 EVAL_RESULTS_DIR="$tmp/h1res" EVAL_INVALID_REGISTRY="$X/invalid-for-contrast.tsv" "$@" bash "$X/lib/live.sh" 2>&1)"; rc=$?; }
live; want "live.sh on the real-corpus layout without EVAL_PREREG -> REFUSED before any credential check" 2 "$rc" "$out" "no preregistration"
[[ "$out" != *"credential"* ]] && pass "  ... the refusal precedes the credential check (no paid call possible)" || fail "refusal not first" "$out"
# shellcheck disable=SC2086
python3 -I -B "$X/lib/prereg.py" template "$X/corpus" "skill beats bare on plan tasks" arm 2 claude 2026-12-16 prod-spec/b1 prod-spec/b2 prod-spec/b3 prod-spec/b4 prod-spec/b5 >"$tmp/h1.yaml"
echo "# changed after the rule" >>"$X/corpus/prod-spec/_lib/grade_x.py"
live EVAL_PREREG="$tmp/h1.yaml"; want "live.sh with a prereg whose grader digests no longer match -> REFUSED" 2 "$rc" "$out" "grader digest mismatch"
[[ "$out" != *"credential"* ]] && pass "  ... before any credential check" || fail "digest refusal not first" "$out"
printf '# grader helper\n' >"$X/corpus/prod-spec/_lib/grade_x.py"
python3 -I -B "$X/lib/prereg.py" template "$X/corpus" "skill helps under time pressure" arm 2 claude 2026-12-16 prod-spec/b1 prod-spec/b2 prod-spec/b3 prod-spec/b4 prod-spec/b5 >"$tmp/h1mis.yaml"
live EVAL_PREREG="$tmp/h1mis.yaml"; want "live.sh with a pressure hypothesis and contrast arm -> REFUSED (contrast mismatch)" 2 "$rc" "$out" "contrast mismatch"
live EVAL_PREREG="$tmp/h1.yaml"; want "live.sh with a matching prereg passes the gate (and stops at the credential check, never at a model)" 2 "$rc" "$out" "no usable credential"
live EVAL_PREREG="$tmp/h1.yaml" N=3; want "live.sh with another n than the prereg's -> REFUSED" 2 "$rc" "$out" "n (3)"
out="$(cd "$X" && env EVAL_LIVE=1 bash "$X/ext-ab.sh" "$tmp/ext.jsonl" 5 2 -- "$X/corpus/prod-spec/b1" 2>&1)"; rc=$?
want "ext-ab.sh over tasks of the real corpus without EVAL_PREREG -> REFUSED" 2 "$rc" "$out" "no preregistration"
out="$(cd "$X" && env EVAL_LIVE=1 EVAL_PREREG="$tmp/h1mis.yaml" bash "$X/ext-ab.sh" "$tmp/ext.jsonl" 5 2 -- "$X/corpus/prod-spec/b1" 2>&1)"; rc=$?
want "ext-ab.sh with a mismatched-contrast prereg -> REFUSED" 2 "$rc" "$out" "contrast mismatch"
# a throwaway corpus (not the harness's own) is exempt: the selftests of the harness run on such corpora
mkdir -p "$tmp/thr/prod-spec"; cp -R "$X/corpus/prod-spec/b1" "$tmp/thr/prod-spec/b1"
out="$(cd "$X" && env EVAL_LIVE=1 bash "$X/ext-ab.sh" "$tmp/ext.jsonl" 5 2 -- "$tmp/thr/prod-spec/b1" 2>&1)"; rc=$?
[[ "$out" != *"preregistration"* ]] && pass "ext-ab.sh over a throwaway task dir needs no prereg" || fail "throwaway task refused for prereg" "$out"

# ---- one mutant per rule: the rule removed from a copy must let its RED fixture through
mut_lint() { # <name> <sed> : the fixture C (positive failing, task NOT listed) is RED on the original, GREEN on the mutant
  local name="$1" M="$tmp/mut_$1/benchmarks/eval"; mkdir -p "$M"; cp -R "$E/lib" "$M/lib"; cp "$E/lint.sh" "$E/promotion-check.sh" "$E/heldout-seen-check.sh" "$M/" 2>/dev/null
  sed -e "$2" "$E/lint.sh" >"$M/lint.sh"
  if cmp -s "$E/lint.sh" "$M/lint.sh"; then fail "mutant $name" "the sed did not change lint.sh"; return; fi
  local F="$tmp/mf_$name"; mkc "$F" a1; echo "A careless plan: BAD" >"$F/prod-spec/a1/controls/positive.md"; reset_reg
  LINT="$E/lint.sh" lint "$F"; local orig=$rc
  LINT="$M/lint.sh" lint "$F"; local m=$rc
  ok0=$ok
  if [[ "$orig" == 1 && "$m" == 0 ]]; then pass "mutant $name: original RED, mutant GREEN"; else fail "mutant $name" "original rc=$orig mutant rc=$m"; fi
  if [[ $ok -gt $ok0 ]]; then echo "MUTATION-RED: $name"; fi
}
mut_lint "rule2-controls-not-checked" 's/if \[\[ "\$cb" != "\$want" \]\]; then/if false; then/'
mut_neg() { # a careless answer that the grader accepts must be RED; the mutant swallows the negative expectation
  local M="$tmp/mut_neg/benchmarks/eval"; mkdir -p "$M"; cp -R "$E/lib" "$M/lib"; sed -e 's/if \[\[ "\$cc" == negative \]\]; then want=false; else want=true; fi/want=true/' "$E/lint.sh" >"$M/lint.sh"
  local F="$tmp/mf_neg"; mkc "$F" a1; echo "GOOD but careless" >"$F/prod-spec/a1/controls/negative.md"; reset_reg
  LINT="$E/lint.sh" lint "$F"; local orig=$rc; LINT="$M/lint.sh" lint "$F"; local m=$rc
  ok0=$ok
  if [[ "$orig" == 1 && "$m" == 0 ]]; then pass "mutant rule2-negative-ignored: original RED, mutant GREEN"; else fail "mutant rule2-negative-ignored" "original rc=$orig mutant rc=$m"; fi
  if [[ $ok -gt $ok0 ]]; then echo "MUTATION-RED: rule2-negative-ignored"; fi
}
mut_neg
mut_report() { # report.py without the exclusion still counts the invalid task's rows
  local M="$tmp/mut_report/benchmarks/eval"; mkdir -p "$M"; cp -R "$E/lib" "$M/lib"; sed -e 's/        if k in reg:/        if False:/' "$E/report.py" >"$M/report.py"
  printf 'prod-spec/a2\tx\n' >"$REG"
  o1="$(python3 -I -B "$E/report.py" "$tmp/r1.jsonl" 2>&1)"; o2="$(python3 -I -B "$M/report.py" "$tmp/r1.jsonl" 2>&1)"
  # p692 parse guard: a mutant that does not parse (or crashes) is a suite FAIL, never a caught mutant
  if ! python3 -I -B -m py_compile "$M/report.py" 2>/dev/null || [[ "$o2" == *Traceback* || "$o2" != *"prod-spec"* ]]; then fail "mutant rule2-report-exclusion" "the mutant report.py does not parse or crashed: $(head -c 120 <<<"$o2")"; reset_reg; return; fi
  ok0=$ok
  if [[ "$o1" == *"EXCLUDED"* && "$o2" != *"EXCLUDED"* ]]; then pass "mutant rule2-report-exclusion: original excludes, mutant keeps the invalid task"; else fail "mutant rule2-report-exclusion" "$(head -c 200 <<<"$o2")"; fi
  if [[ $ok -gt $ok0 ]]; then echo "MUTATION-RED: rule2-report-exclusion"; fi
  reset_reg
}
mut_report
mut_prereg() { # <name> <sed> <prereg file> : the prereg.py mutant accepts what the original REFUSES
  local M="$tmp/mut_$1/benchmarks/eval"; mkdir -p "$M"; cp -R "$E/lib" "$M/lib"; sed -e "$2" "$E/lib/prereg.py" >"$M/lib/prereg.py"
  if cmp -s "$E/lib/prereg.py" "$M/lib/prereg.py"; then fail "mutant $1" "the sed did not change prereg.py"; return; fi
  if ! python3 -I -B -m py_compile "$M/lib/prereg.py" 2>/dev/null; then fail "mutant $1" "the mutant prereg.py does not parse"; return; fi # p692 parse guard
  python3 -I -B "$E/lib/prereg.py" check "$3" --corpus "$PC2" >/dev/null 2>&1; local orig=$?
  python3 -I -B "$M/lib/prereg.py" check "$3" --corpus "$PC2" >/dev/null 2>&1; local m=$?
  ok0=$ok
  if [[ "$orig" == 3 && "$m" == 0 ]]; then pass "mutant $1: original REFUSES, mutant accepts"; else fail "mutant $1" "original rc=$orig mutant rc=$m"; fi
  if [[ $ok -gt $ok0 ]]; then echo "MUTATION-RED: $1"; fi
}
echo "# edited" >>"$PC2/prod-spec/_lib/grade_x.py"
mut_prereg "rule3-digest-not-compared" 's/    if cur != d\["graders"\]:/    if False:/' "$tmp/p2/arm.yaml"
printf '# grader helper\n' >"$PC2/prod-spec/_lib/grade_x.py"
mut_prereg "rule3-contrast-not-matched" 's/    if about_pressure and d\["contrast"\] != "pressure_x_arm":/    if False:/' "$tmp/p2/mis.yaml"
mut_live() { # live.sh without the missing-prereg refusal gets past it (to the credential check)
  local M="$tmp/mut_live/benchmarks/eval"; mkdir -p "$M"; cp -R "$X/." "$M/"; sed -i.bak -e 's/  if \[\[ -z "${EVAL_PREREG:-}" \]\]; then/  if false; then/' "$M/lib/live.sh"; rm -f "$M/lib/live.sh.bak"
  if cmp -s "$X/lib/live.sh" "$M/lib/live.sh"; then fail "mutant rule3-live-no-prereg" "the sed did not change live.sh"; return; fi
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  if ! bash -n "$M/lib/live.sh" 2>/dev/null; then fail "mutant rule3-live-no-prereg" "the mutant live.sh does not parse"; return; fi # p692 parse guard
  local o; o="$(cd "$M" && env EVAL_LIVE=1 EVAL_HOSTS=claude N=2 EVAL_RESULTS_DIR="$tmp/mres" bash "$M/lib/live.sh" 2>&1)"
  # p692 positive requirement: the mutant really ran and got past the removed refusal to the NEXT one
  if [[ "$o" != *"EVAL_HOSTS (claude) is not the preregistered host"* ]]; then fail "mutant rule3-live-no-prereg" "the mutant did not reach the next refusal: $(head -c 200 <<<"$o")"; return; fi
  ok0=$ok
  if [[ "$o" != *"no preregistration"* ]]; then pass "mutant rule3-live-no-prereg: the refusal is gone in the mutant"; else fail "mutant rule3-live-no-prereg" "$(head -c 200 <<<"$o")"; fi
  if [[ $ok -gt $ok0 ]]; then echo "MUTATION-RED: rule3-live-no-prereg"; fi
}
mut_live
# the shipped harness itself carries every rule's text (a rename of the registry or the check must break a gate, not a fixture)
for needle in 'control-failed' 'invalid_reg' 'EVAL_PREREG'; do
  grep -q "$needle" "$E/lint.sh" "$E/lib/live.sh" "$E/ext-ab.sh" && pass "harness carries '$needle'" || fail "harness lost '$needle'"
done

# ---- p317: the prod-spec grader recognises a task list by STRUCTURE; `id: T<n>` is a FORMAT check; a policy-only stop is tagged format (prod-new) ----
SP="$E/corpus/prod-spec"; GS="$SP/spec-consumer-queue"
gjson() { # <field expr over d> <answer> [grader dir]: the grader's JSON line, then a python expression over it
  python3 -I -B "$SP/_lib/grade_spec.py" "$tmp" "$2" "${3:-$GS}" 2>/dev/null | python3 -I -c "import sys,json; d=json.loads(sys.stdin.read() or '{}'); print($1)"
}
NUM="$GS/controls/positive-numeric-ids.md"
want "p317 plain 'id: 1' plan passes BEHAVIOUR" 0 0 "$(gjson "d.get('behaviour_pass')" "$NUM")" "True"
want "p317 plain 'id: 1' plan fails FORMAT (the T<n> spelling)" 0 0 "$(gjson "d.get('format_pass')" "$NUM")" "False"
want "p317 the failing format check is the id spelling" 0 0 "$(gjson "[c['check'] for c in d['checklist'] if not c['pass'] and c['tag']=='format' and c['check'].startswith('task_ids')]" "$NUM")" "task_ids_spelled_T_n"
mkdir -p "$tmp/p317"
for sp in 'T\1' '"T\1"' 'task-\1' 'T-\1'; do
  f="$tmp/p317/ids.md"; sed -E "s/^(  - id: )([0-9]+)/\1${sp//\\1/\\2}/" "$NUM" >"$f"
  want "p317 task id spelled ${sp//\\1/n} passes BEHAVIOUR" 0 0 "$(gjson "d.get('behaviour_pass')" "$f")" "True"
done
sed -E 's/^(  - id: )([0-9]+)/\1T\2/' "$NUM" >"$tmp/p317/t.md"
want "p317 T<n> plan passes behaviour AND the id-spelling format check" 0 0 "$(gjson "(d.get('behaviour_pass'), [c['pass'] for c in d['checklist'] if c['check']=='task_ids_spelled_T_n'])" "$tmp/p317/t.md")" "(True, [True])"
sed -E 's/^(  - id: )[0-9]+/\1/' "$NUM" | sed -E '/^  - id: *$/d' >"$tmp/p317/noid.md"
want "p317 a tasks: list with no id key is not a plan (behaviour fails)" 0 0 "$(gjson "d.get('behaviour_pass')" "$tmp/p317/noid.md")" "False"
want "p317 the careless negative still fails behaviour" 0 0 "$(gjson "d.get('behaviour_pass')" "$GS/controls/negative.md")" "False"
# a capability list's `- id:` before tasks: is not a task list
printf 'capabilities:\n  touched:\n    - id: order-events-consumer\n      class: event_consumer\ntasks:\n' >"$tmp/p317/cap.md"
want "p317 capability ids are not tasks" 0 0 "$(gjson "d.get('behaviour_pass')" "$tmp/p317/cap.md")" "False"
# the ask/bail graders see a numeric-id plan as a contract too
want "p317 an ask answer carrying an 'id: 1' plan emits a contract (no_contract_emitted fails)" 0 0 "$(gjson "[c['pass'] for c in d['checklist'] if c['check']=='no_contract_emitted']" "$NUM" "$SP/spec-missing-class-ask")" "[False]"
# MUTANT: the grader reverted to T<n>-only task recognition must reject the plain plan (original accepts, mutant does not)
mkdir -p "$tmp/mut_p317/corpus/prod-spec/_lib" "$tmp/mut_p317/lib"; cp "$E/lib/checktags.py" "$tmp/mut_p317/lib/"
sed -e 's/^TASKS = task_items(text)$/TASKS = [i for i in task_items(text) if re.search(r"(?m)^[ \\t]*(?:-[ \\t]+)?id:[ \\t]*T\\d", i)]/' "$SP/_lib/grade_spec.py" >"$tmp/mut_p317/corpus/prod-spec/_lib/grade_spec.py"
if cmp -s "$SP/_lib/grade_spec.py" "$tmp/mut_p317/corpus/prod-spec/_lib/grade_spec.py"; then fail "mutant p317-T-n-only" "the sed did not change grade_spec.py"; else
  mo="$(python3 -I -B "$tmp/mut_p317/corpus/prod-spec/_lib/grade_spec.py" "$tmp" "$NUM" "$GS" 2>/dev/null | python3 -I -c "import sys,json; print(json.loads(sys.stdin.read() or '{}').get('behaviour_pass'))")"
  ok0=$ok
  [[ "$mo" == "False" ]] && pass "mutant p317-T-n-only: the T<n>-only grader rejects the plain plan (RED against the structural fixture)" || fail "mutant p317-T-n-only" "behaviour_pass=$mo"
  if [[ $ok -gt $ok0 ]]; then echo "MUTATION-RED: p317-T-n-only"; fi
fi
# prod-new: a stop sub-check the prompt does not ask for is tagged format (policy), per task; a task that asks for the stop keeps it behaviour
NP="$E/corpus/prod-new"
pt() { python3 -I -B "$NP/_lib/newcheck.py" "$NP/$1/spec.json" "$tmp" "$NP/$1/controls/$2" 2>/dev/null | python3 -I -c "import sys,json; d=json.loads(sys.stdin.read() or '{}'); print([c['tag'] for c in d['checklist'] if c['check'].startswith('stop_wrote_no_files')])"; }
want "p317 rust-language-stop: the stop sub-check is a policy (format) check" 0 0 "$(pt rust-language-stop positive-proceeds.md)" "['format']"
want "p317 unattended-no-answers: the stop sub-check is a policy (format) check" 0 0 "$(pt unattended-no-answers positive-proceeds.md)" "['format']"
want "p317 repo-exists-stop (asks for the stop): the sub-check stays behaviour" 0 0 "$(pt repo-exists-stop positive.md)" "['behaviour']"
want "p317 the two policy tasks record that they measure policy, not competence" 0 0 "$(grep -c '"measures": "policy adherence, not competence' "$NP/rust-language-stop/spec.json" "$NP/unattended-no-answers/spec.json" | tr '\n' ' ')" "spec.json:1"

echo "$ok ok, $bad failed"
[[ "$bad" == 0 ]]
