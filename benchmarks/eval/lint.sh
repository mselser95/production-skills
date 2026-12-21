#!/usr/bin/env bash
# lint.sh -- corpus lint. Hermetic: no agent, no network.
#
# WHY THIS EXISTS. A grader that always passes makes every skill look helpful; one
# that always fails makes every skill look useless; a prompt that names the skill
# leaks the arm into the "bare" run. None of those is visible in a success rate.
# So each task must show its grader RED on the unsolved fixture and GREEN on the
# reference solution, and each skill with tasks must keep a held-out task.
#
# task.json needs a non-empty string `kind` and a non-empty string `language`; a skill with _lib/output.schema.json needs a reference
# that writes a JSON object.
# A task may carry prompt.variants/*.md (paraphrases; lib/variant.py documents the rule, check lints it).
# A heldout task also needs a `promotion` record (see promotion-check.sh), checked on the default corpus root.
# Usage: lint.sh [--allow-empty] [--shard I/N] [corpus-root]    (default root: benchmarks/eval/corpus)
# --shard I/N (CI runs one leg per I, `make eval-leg LEG=lint<I>`): every task is still VALIDATED (task.json, plan files: cheap) but only the tasks at
# position k = I (mod N) of the corpus walk get the expensive RED/GREEN grader runs, so the N shards together run every task exactly once (case 7sh of
# selftest.d/01-lib-lint.sh proves the partition on a fixture corpus and that a shard that drops a task is RED). A shard prints `lint-shard-ran: <skill>/<task>` per
# task it ran. Without --shard every task runs (make eval, the local default).
# A failed RED/GREEN check keeps its evidence (grader stdout/stderr, solve stderr, exit code, timing, each scrubbed by lib/keepcell.py) in
# ${EVAL_LINT_KEEP:-<repo>/.eval-lint-failures}/<UTC timestamp>-<task-id>/ (mode 0700) and the FAIL line names it; a pass keeps nothing.
# Exit:  0 ok | 1 a check failed | 2 no task found (--allow-empty: 0, says it checked nothing)
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/workdir.sh
source "$here/lib/workdir.sh"
allow_empty=0 root="" default_root=0 shard_i=0 shard_n=0 want_shard=0
for a in "$@"; do
  if (( want_shard )); then want_shard=0
    [[ "$a" =~ ^([0-9]+)/([1-9][0-9]*)$ && "${BASH_REMATCH[1]}" -lt "${BASH_REMATCH[2]}" ]] || { echo "lint: FAIL -- --shard wants I/N with 0 <= I < N, got '$a'" >&2; exit 2; }
    shard_i="${BASH_REMATCH[1]}" shard_n="${BASH_REMATCH[2]}"; continue
  fi
  case "$a" in --allow-empty) allow_empty=1 ;; --shard) want_shard=1 ;; *) root="$a" ;; esac
done
(( ! want_shard )) || { echo "lint: FAIL -- --shard wants I/N" >&2; exit 2; }
[[ -n "$root" ]] || default_root=1
root="${root:-$here/corpus}"
skills="prod-bootstrap prod-curate prod-implement prod-incident prod-new prod-ops prod-review prod-spec prod-test-synth prod-architect prod-db-expert"
fails=0 checked=0 ran=0
controls_skills="prod-implement prod-spec prod-new"; invalid_reg="${EVAL_INVALID_REGISTRY:-$here/invalid-for-contrast.tsv}"; invalid_seen=0
controls_on="${EVAL_LINT_CONTROLS:-$default_root}"
fail() { printf '  FAIL  %-34s %s\n' "$1" "$2"; fails=$((fails + 1)); }
# failx <task> <file> <line> <rule> <reason> [value]: the FAIL line, then the evidence line a CI log can be diagnosed from: <file>:<line>: <rule>: <reason>
# [value=<offending value, <= 40 chars, from task.json only>]. Never a grader's or a fixture's raw output (keep_evidence holds that, scrubbed).
failx() {
  fail "$1" "$5"
  printf '        %s:%s: %s: %s%s\n' "$2" "$3" "$4" "$5" "${6:+ [value=$6]}"
}

tmp="$(mktemp -d "${TMPDIR:-/tmp}/eval-lint.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

# keep_evidence <task-id> <phase> <rc> <seconds> [file...]: the flake that could not be diagnosed (a grader failed under load, then never
# again) had its evidence deleted with $tmp. Prints the kept dir. Files go through keepcell.py (bounded scrub); never raw.
keep_evidence() {
  local id="$1" ph="$2" rc="$3" secs="$4" k d f; shift 4
  k="${EVAL_LINT_KEEP:-$here/../../.eval-lint-failures}"
  d="$k/$(date -u +%Y%m%dT%H%M%SZ)-${id//\//_}.$$"
  (umask 077; mkdir -p "$d") 2>/dev/null && chmod 700 "$k" "$d" 2>/dev/null || { printf '(evidence not kept: cannot create %s)' "$d"; return 0; }
  printf 'task=%s\nphase=%s\nexit=%s\nseconds=%s\nloadavg=%s\n' "$id" "$ph" "$rc" "$secs" "$(sysctl -n vm.loadavg 2>/dev/null || cat /proc/loadavg 2>/dev/null)" >"$d/meta.txt"
  for f in "$@"; do
    [[ -f "$f" ]] || continue
    python3 -I -B "$here/lib/keepcell.py" "$f" "$d/$(basename "$f")" 2>/dev/null || echo "[keepcell unavailable: not kept]" >"$d/$(basename "$f")"
  done
  printf '%s' "$d"
}

# validate_task_json <file> <dirname-skill> <dirname-id>  -> prints problems, one per line
validate() {
  python3 -I -B - "$1" "$2" "$3" "$skills" <<'PY'
import json, sys
f, dskill, did, skills = sys.argv[1:5]
_txt = open(f, encoding="utf-8", errors="replace").read() if __import__("os").path.isfile(f) else ""
def P(rule, msg, key=None, file=None, val=None):
    # one problem = "rule<TAB>file<TAB>line<TAB>reason<TAB>value": lint.sh prints the FAIL line and then <file>:<line>: <rule>: <reason>
    line = 1
    if key is not None:
        for i, l in enumerate(_txt.splitlines(), 1):
            if '"%s"' % key in l: line = i; break
    # the offending value only when it cannot carry a secret: a number/bool/null, or the TYPE of anything else
    v = "" if val is None else (repr(val)[:20] if isinstance(val, (int, float, bool)) else "<%s>" % type(val).__name__)
    sys.stdout.write("\t".join([rule, file or f, str(line), msg.replace("\t", " ").replace("\n", " "), v]) + "\n")
try:
    t = json.load(open(f))
except Exception as e:
    P("task-json-parse", "task.json does not parse: %s" % e); sys.exit(0)
if not isinstance(t, dict):
    P("task-json-shape", "task.json is not an object"); sys.exit(0)
num = lambda v: isinstance(v, (int, float)) and not isinstance(v, bool)
spec = {"id": lambda v: isinstance(v, str) and v, "skill": lambda v: isinstance(v, str) and v,
        "split": lambda v: v in ("dev", "heldout"), "prompt": lambda v: isinstance(v, str) and v.strip(),
        "timeout_s": lambda v: isinstance(v, int) and not isinstance(v, bool) and v > 0,
        "max_budget_usd": lambda v: num(v) and v > 0,
        "agent_mode": lambda v: v in ("read-only", "workspace-write"),
        "kind": lambda v: isinstance(v, str) and v.strip(),
        "language": lambda v: isinstance(v, str) and v.strip()}
for k, ok in spec.items():
    if k not in t: P("task-json-key-missing", "task.json missing key '%s'" % k)
    elif not ok(t[k]): P("task-json-key-type", "task.json key '%s' has the wrong type/value" % k, k, val=t[k])
if t.get("skill") != dskill: P("skill-dir-mismatch", "skill '%s' != parent dir '%s'" % (t.get("skill"), dskill), "skill")
if dskill not in skills.split(): P("skill-unknown", "parent dir '%s' is not one of the eleven skills" % dskill, "skill")
if t.get("id") != did: P("id-dir-mismatch", "id '%s' != dir name '%s'" % (t.get("id"), did), "id")
p = t.get("prompt")
if isinstance(p, str) and dskill.lower() in p.lower(): P("prompt-names-skill", "prompt names the skill '%s'" % dskill, "prompt")
# optional paraphrase axis (lib/variant.py selects, THIS is its lint): <task>/prompt.variants/*.md carry a prompt only (the grader is grade.sh), are
# distinct from the base and from each other after whitespace/case normalisation, stay within 0.6-1.6 x the base prompt's length (and >= 40 characters),
# and never name the skill
import os, re
vdir = os.path.join(os.path.dirname(os.path.abspath(f)), "prompt.variants")
if os.path.isdir(vdir):
    norm = lambda s: re.sub(r"\s+", " ", s).strip().casefold()
    base = t.get("prompt") if isinstance(t.get("prompt"), str) else ""
    seen = {norm(base): "the base prompt"}
    names = []
    for fn in sorted(os.listdir(vdir)):
        p = os.path.join(vdir, fn)
        if not (fn.endswith(".md") and os.path.isfile(p) and not os.path.islink(p)):
            P("variant-not-md", "prompt.variants/%s is not a regular *.md file (the grader is the task's grade.sh; a variant carries a prompt only)" % fn, file=p)
            continue
        names.append(fn[:-3])
        s = open(p, encoding="utf-8").read()
        s = s[:-1] if s.endswith("\n") else s
        n = fn[:-3]
        if not s.strip():
            P("variant-empty", "variant %s is empty" % n, file=p); continue
        k = norm(s)
        if k in seen: P("variant-identical", "variant %s is identical to %s after whitespace/case normalisation (not a paraphrase)" % (n, seen[k]), file=p)
        else: seen[k] = "variant " + n
        if len(s) < 40: P("variant-short", "variant %s is shorter than 40 characters" % n, file=p)
        if base and not (0.6 * len(base) <= len(s) <= 1.6 * len(base)):
            P("variant-length", "variant %s has %d characters, outside 0.6-1.6 x the base prompt's %d" % (n, len(s), len(base)), file=p)
        if dskill.lower() in s.lower(): P("variant-names-skill", "variant %s names the skill '%s'" % (n, dskill), file=p)
    if not names: P("variant-none", "prompt.variants/ has no *.md variant (remove the directory or add the paraphrases)", file=vdir)
print("SPLIT=%s" % t.get("split"), file=sys.stderr)
PY
}

if [[ -d "$root" ]]; then
  for sdir in "$root"/*/; do
    [[ -d "$sdir" ]] || continue
    s="$(basename "$sdir")"; have_task=0 have_held=0
    case "$s" in _*|.*) continue ;; esac   # _lib etc.: shared corpus helpers, not a skill
    for tdir in "$sdir"*/; do
      [[ -f "$tdir/task.json" || -d "$tdir" ]] || continue
      tdir="${tdir%/}"; case "$(basename "$tdir")" in _*|.*) continue ;; esac
      t="$s/$(basename "$tdir")"; have_task=1; checked=$((checked + 1))
      probs="$(validate "$tdir/task.json" "$s" "$(basename "$tdir")" 2>"$tmp/split")"
      if [[ -n "$probs" ]]; then
        while IFS=$'\t' read -r pr pf pl pm pv; do failx "$t" "$pf" "$pl" "$pr" "$pm" "$pv"; done <<<"$probs"
      fi
      grep -q '^SPLIT=heldout$' "$tmp/split" && have_held=1
      bad=0
      for x in grade.sh reference/solve.sh; do
        [[ -x "$tdir/$x" ]] || { failx "$t" "$tdir/$x" 1 task-script-missing "$x missing or not executable"; bad=1; }
      done
      [[ $bad -eq 0 ]] || continue
      # (a0) prod-curate screening needs >= 5 behaviour-preserving refactor revisions (prod-curate/SKILL.md: "PROD_REFACTOR_CORPUS < 5 commits ...
      # blocks the WHOLE batch"): a fixture that ships fewer never reaches the step it was built to test (cur-14, 4/4 cells bailed on every hold)
      if [[ "$s" == prod-curate && -d "$tdir/fixture/refactor_corpus" ]]; then
        nref="$(find "$tdir/fixture/refactor_corpus" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"
        (( nref >= 5 )) || failx "$t" "$tdir/fixture/refactor_corpus" 1 refactor-corpus-short "refactor_corpus has $nref revision(s), prod-curate needs >= 5 or it blocks the whole batch"
      fi
      # SHARD: the validation above ran for every task; the grader runs below belong to the one shard whose index matches this task's position
      if (( shard_n > 0 )) && (( (checked - 1) % shard_n != shard_i )); then continue; fi
      ran=$((ran + 1)); (( shard_n == 0 )) || echo "lint-shard-ran: $t"
      # (a) RED on the unsolved fixture: empty agent output must FAIL the grader
      w="$tmp/a-work"; rm -rf "$w"; : >"$tmp/empty.txt"
      if ! eval_mkworkdir "$tdir" "$w"; then failx "$t" "$tdir/fixture" 1 fixture-workdir "fixture/setup could not build a workdir"; continue; fi
      # (a2) PLAN/DIFF: a fixture that carries a change plan must have the diff do exactly what the plan declares (lib/plandiff.py),
      # on the very workdir a cell starts from: a review obeys its rules on a plan that lies, so every clean cell would be a false positive
      pd="$(python3 -I -B "$here/lib/plandiff.py" "$w" 2>/dev/null)" || failx "$t" "$tdir/fixture" 1 plan-diff-unrunnable "plan/diff check could not run"
      if [[ -n "$pd" ]]; then while IFS= read -r l; do failx "$t" "$tdir/fixture" 1 plan-diff "plan/diff: $l"; done <<<"$pd"; fi
      t0=$SECONDS
      (cd "$tmp" && bash "$tdir/grade.sh" "$w" "$tmp/empty.txt") >"$tmp/g.out" 2>"$tmp/g.err"; rc=$?
      if [[ $rc -ne 1 ]]; then
        kd="$(keep_evidence "$t" unsolved "$rc" "$((SECONDS - t0))" "$tmp/g.out" "$tmp/g.err")"
        failx "$t" "$tdir/grade.sh" 1 grader-not-red "grader exit $rc on the UNSOLVED fixture, want 1 (vacuous or broken grader) [evidence: $kd]"
      fi
      # (b) GREEN on the reference solution
      w="$tmp/b-work"; rm -rf "$w"; : >"$tmp/ref.txt"
      eval_mkworkdir "$tdir" "$w" || { failx "$t" "$tdir/fixture" 1 fixture-workdir "fixture/setup could not build a workdir"; continue; }
      t0=$SECONDS
      (cd "$w" && bash "$tdir/reference/solve.sh" "$w" "$tmp/ref.txt") >/dev/null 2>"$tmp/solve.err" \
        || { kd="$(keep_evidence "$t" solve "$?" "$((SECONDS - t0))" "$tmp/solve.err")"; failx "$t" "$tdir/reference/solve.sh" 1 reference-solve-failed "reference/solve.sh failed [evidence: $kd]"; continue; }
      if [[ -f "$sdir/_lib/output.schema.json" ]]; then   # the agent must answer under a schema: so must the reference
        python3 -I -B -c 'import json,sys; assert isinstance(json.load(open(sys.argv[1])),dict)' "$tmp/ref.txt" 2>/dev/null \
          || { failx "$t" "$tdir/reference/solve.sh" 1 reference-output-not-json "reference/solve.sh did not write a JSON object to the output file (the skill has $s/_lib/output.schema.json)"; continue; }
      fi
      t0=$SECONDS
      (cd "$tmp" && bash "$tdir/grade.sh" "$w" "$tmp/ref.txt") >"$tmp/g.out" 2>"$tmp/g.err"; rc=$?
      if [[ $rc -ne 0 ]]; then
        kd="$(keep_evidence "$t" reference "$rc" "$((SECONDS - t0))" "$tmp/g.out" "$tmp/g.err" "$tmp/solve.err")"
        failx "$t" "$tdir/grade.sh" 1 grader-not-green "grader exit $rc on the REFERENCE solution, want 0 [evidence: $kd]"
      fi
      tail -n 1 "$tmp/g.out" | python3 -I -B -c 'import json,sys; assert isinstance(json.loads(sys.stdin.read()),dict)' 2>/dev/null \
        || failx "$t" "$tdir/grade.sh" 1 grader-no-json "grader did not print one JSON object line"
      # (c) CONTROLS (rule 2, notes/papers/2026-12-16-eval-construct-validity.md): a task enters an arm contrast only if its grader PASSES ON BEHAVIOUR a
      # competent answer written in plain words (controls/positive.md, no skill label) and FAILS on behaviour a careless one (controls/negative.md).
      # Both are graded on a fresh workdir. A task that fails either is `invalid-for-contrast`: it must be listed in invalid-for-contrast.tsv (report.py
      # excludes it and counts it); a failing task NOT listed, or a listed one that now passes, is a lint FAIL. A missing control is a FAIL on the
      # controlled skills of the real corpus (EVAL_LINT_CONTROLS=1 forces the check on another root; EVAL_LINT_CONTROLS=0 turns it off).
      if (( controls_on )) && [[ " $controls_skills " == *" $s "* || -d "$tdir/controls" ]]; then
        cwhy=""
        # positive.md is required, and every further positive-*.md (the same competent answer spelled another plain way) must pass too: a
        # grader that only accepts ONE spelling of a behaviour is a construct bug the variants expose
        cfiles=("$tdir/controls/positive.md"); for cv in "$tdir"/controls/positive-*.md; do [[ -f "$cv" ]] && cfiles+=("$cv"); done
        cfiles+=("$tdir/controls/negative.md")
        for cf in "${cfiles[@]}"; do
          cc="$(basename "$cf" .md)"
          if [[ ! -f "$cf" ]]; then
            if [[ " $controls_skills " == *" $s "* ]]; then failx "$t" "$cf" 1 control-missing "controls/$cc.md is missing: no task enters a contrast without both controls"; fi
            continue
          fi
          w="$tmp/c-work"; rm -rf "$w"
          eval_mkworkdir "$tdir" "$w" || { failx "$t" "$tdir/fixture" 1 fixture-workdir "fixture/setup could not build a workdir"; continue; }
          (cd "$tmp" && bash "$tdir/grade.sh" "$w" "$cf") >"$tmp/c.out" 2>"$tmp/c.err"; crc=$?
          cb="$(tail -n 1 "$tmp/c.out" | python3 -I -B -c 'import json,sys
try: v=json.loads(sys.stdin.read()).get("behaviour_pass")
except Exception: v=None
print({True: "true", False: "false"}.get(v, "none"))' 2>/dev/null)"
          if [[ "$cc" == negative ]]; then want=false; else want=true; fi
          if [[ "$cb" != "$want" ]]; then cwhy="${cwhy:+$cwhy; }$cc control: behaviour_pass=$cb (grader exit $crc), want $want"; fi
        done
        if [[ -n "$cwhy" ]]; then
          if grep -q "^$t	" "$invalid_reg" 2>/dev/null; then echo "  INVALID-FOR-CONTRAST  $t ($cwhy)"; invalid_seen=$((invalid_seen + 1))
          else failx "$t" "$tdir/controls" 1 control-failed "$cwhy; fix the grader or list the task in invalid-for-contrast.tsv"; fi
        elif grep -q "^$t	" "$invalid_reg" 2>/dev/null; then
          failx "$t" "$invalid_reg" 1 control-stale-invalid "task passes both controls but is still listed invalid-for-contrast: drop the row"
        fi
      fi
    done
    if [[ $have_task -eq 1 && $have_held -eq 0 ]]; then failx "$s" "${sdir%/}" 1 heldout-missing "no heldout task for this skill"; fi
    # the answer schema goes to Codex as its structured-output schema: outside the strict subset the API refuses the cell
    for tsch in "$sdir"*/output.schema.json; do   # a task's own schema goes to the host too
      [[ -f "$tsch" ]] || continue
      if ! serr=$(python3 -I -B "$here/lib/strict_schema.py" "$tsch" 2>&1); then
        failx "$s" "$tsch" 1 schema-not-strict "task output.schema.json is not strict-structured-output compatible: $(printf '%s' "$serr" | head -n 1)"
      fi
    done
    if [[ -f "$sdir/_lib/output.schema.json" ]] && ! serr=$(python3 -I -B "$here/lib/strict_schema.py" "$sdir/_lib/output.schema.json" 2>&1); then
      failx "$s" "$sdir/_lib/output.schema.json" 1 schema-not-strict "_lib/output.schema.json is not strict-structured-output compatible: $(printf '%s' "$serr" | head -n 1)"
    fi
  done
fi

# promotion rule (promotion-check.sh): every heldout task of the REAL corpus carries a DEV bare-arm probe record or "legacy".
# Only the default root: the selftest fixtures name their own root and are not promotion candidates.
if (( default_root )); then
  pout="$(bash "$here/promotion-check.sh" "$root" 2>&1)" || { printf '%s\n' "$pout" | grep FAIL; fails=$((fails + 1)); }
  # seen ledger (heldout-seen-check.sh): a heldout task marked seen at-or-before the skill tree it is cited for is not clean evidence
  sout="$(bash "$here/heldout-seen-check.sh" "$root" 2>&1)" || { printf '%s\n' "$sout" | grep FAIL; fails=$((fails + 1)); }
  seen_summary="$(printf '%s\n' "$sout" | grep '^heldout-')"
fi

if (( checked == 0 )); then
  if (( allow_empty )); then echo "lint: ok -- 0 tasks under $root; checked nothing (--allow-empty)"; exit 0; fi
  echo "lint: FAIL -- no task found under $root; nothing checked is not a pass" >&2; exit 2
fi
if (( fails )); then echo "lint: $fails failure(s) across $checked task(s)" >&2; exit 1; fi
(( shard_n == 0 )) || echo "lint: shard $shard_i/$shard_n ran $ran of $checked task(s); the other shards run the rest"
[[ -z "${seen_summary:-}" ]] || printf '%s\n' "$seen_summary"
(( invalid_seen == 0 )) || echo "lint: $invalid_seen task(s) invalid-for-contrast (listed in invalid-for-contrast.tsv; excluded from arm contrasts by report.py)"
echo "lint: ok -- $checked task(s): schema, no skill leak, plan matches diff, grader RED on unsolved + GREEN on reference, heldout present, heldout promotion recorded"
