#!/usr/bin/env bash
# live.sh -- the paid run behind `make eval-live`: every corpus task (of the SPLIT) x both
# hosts x the three arms x N reps, one row each, then the report beside the results.
# It spends real money, so it refuses to run unless EVAL_LIVE=1 and always
# prints the plan first.
#   N=3                      reps per cell
#   EVAL_MODEL_CLAUDE / EVAL_MODEL_CODEX   optional model per host
#   EVAL_HOSTS="claude codex"              hosts to run
#   SPLIT=dev|heldout|all                  which tasks (task.json "split"); default all; anything else exits 2
set -uo pipefail
# the host CLI's version is captured once per run (lib/provenance.py), not once per cell
EVAL_PROV_CACHE="$(mktemp "${TMPDIR:-/tmp}/eval-prov.XXXXXX")" || exit 2
export EVAL_PROV_CACHE
trap 'rm -f "$EVAL_PROV_CACHE"' EXIT
export PYTHONDONTWRITEBYTECODE=1
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
repo="$(cd "$here/../.." && pwd)"
n="${N:-3}" hosts="${EVAL_HOSTS:-claude codex}"
tasks=()
corpus="${EVAL_CORPUS:-$here/corpus}"   # a PATH, never evaluated
split="${SPLIT:-all}"
case "$split" in dev|heldout|all) ;; *) echo "eval-live: SPLIT must be dev|heldout|all (got '$split')" >&2; exit 2 ;; esac
# a paid run on the stub host is meaningless: refused, unless the corpus is a throwaway one (the selftest's own live.sh cases)
if [[ "${EVAL_LIVE:-0}" == 1 && " $hosts " == *" stub "* && "$(cd "$corpus" 2>/dev/null && pwd -P)" == "$(cd "$here/corpus" && pwd -P)" ]]; then
  echo "eval-live: REFUSING -- EVAL_HOSTS includes the stub host: a paid run on a fake host measures nothing" >&2; exit 2
fi
# PREREGISTRATION (rule 3, lib/prereg.py): a live run on the REAL corpus needs EVAL_PREREG=<prereg.yaml> whose grader digests match the current graders;
# the tasks (EVAL_TASKS=<skill>/<task>,... picks them), n, host and arms of the run must equal the file's. A throwaway corpus (the selftests') is exempt.
prereg_req=0; arms_list="skill bare sabotaged"; only_tasks=""
real_corp="$(cd "$here/corpus" 2>/dev/null && pwd -P)"
if [[ -n "$real_corp" && "$(cd "$corpus" 2>/dev/null && pwd -P)" == "$real_corp" ]]; then prereg_req=1; fi
if (( prereg_req )) && [[ "${EVAL_LIVE:-0}" == 1 ]]; then
  if [[ -z "${EVAL_PREREG:-}" ]]; then
    echo "eval-live: REFUSING -- no preregistration: set EVAL_PREREG=<prereg.yaml> (hypothesis, contrast, arms, tasks, n and the grader digests, written BEFORE the first live call; lib/prereg.py template)" >&2; exit 2
  fi
  [[ "$hosts" == "$(python3 -I -B "$here/lib/prereg.py" get "$EVAL_PREREG" host 2>/dev/null)" ]] \
    || { echo "eval-live: REFUSING -- EVAL_HOSTS ($hosts) is not the preregistered host" >&2; exit 2; }
  only_tasks="$(python3 -I -B "$here/lib/prereg.py" get "$EVAL_PREREG" tasks 2>/dev/null)" || { echo "eval-live: REFUSING -- unreadable preregistration $EVAL_PREREG" >&2; exit 2; }
  arms_list="skill bare"
fi
for t in "$corpus"/*/*/; do
  [[ -f "$t/task.json" ]] || continue
  if [[ -n "$only_tasks" && " $only_tasks " != *" $(basename "$(dirname "${t%/}")")/$(basename "${t%/}") "* ]]; then continue; fi
  if [[ "$split" != all ]]; then
    [[ "$(python3 -I -B "$here/lib/jget.py" "$t/task.json" split 2>/dev/null)" == "$split" ]] || continue
  fi
  tasks+=("${t%/}")
done
sha="$(cd "$repo" && git log -1 --format=%h -- benchmarks/eval 2>/dev/null)"; sha="${sha:-unknown}"
seed="${EVAL_SEED:-$(date -u +%s)}"
# one file per live run (UTC date AND time): a same-day rerun cannot append duplicate reps
res="${EVAL_RESULTS_DIR:-$here/results}/$(date -u +%Y-%m-%dT%H%M%SZ)-$sha.jsonl"
mkdir -p "$(dirname "$res")"
cells=$(( ${#tasks[@]} * $(wc -w <<<"$hosts") * 3 * n ))
echo "eval-live plan: split $split, ${#tasks[@]} task(s) x hosts [$hosts] x arms [skill bare sabotaged] x $n rep(s) = $cells cell(s)"
echo "  results: $res (+ .md beside it)"
echo "  arm-order seed: $seed (stored in every row as order_seed)"
if [[ "${EVAL_LIVE:-0}" != 1 ]]; then
  echo "eval-live: REFUSING -- this spends real money. Re-run with EVAL_LIVE=1 (e.g. EVAL_LIVE=1 make eval-live N=3)." >&2
  exit 2
fi
if (( ${#tasks[@]} == 0 )); then echo "eval-live: no tasks under corpus/ -- nothing to run" >&2; exit 2; fi
if (( prereg_req )); then
  echo "eval-live prereg plan: ${#tasks[@]} task(s) x hosts [$hosts] x arms [$arms_list] x $n rep(s) = $(( ${#tasks[@]} * $(wc -w <<<"$hosts") * $(wc -w <<<"$arms_list") * n )) cell(s) under $EVAL_PREREG"
  rel=""; for t in ${tasks[@]+"${tasks[@]}"}; do rel="${rel:+$rel,}$(basename "$(dirname "$t")")/$(basename "$t")"; done
  python3 -I -B "$here/lib/prereg.py" check "$EVAL_PREREG" --corpus "$corpus" --tasks "$rel" --n "$n" --arms "${arms_list// /,}" \
    || { echo "eval-live: REFUSING -- the preregistration does not cover this run (see above); no model call was made" >&2; exit 2; }
fi
# A3: one credential check per host BEFORE the paid loop (prints ok/missing, never a secret)
for h in $hosts; do
  if [[ "$(bash "$here/lib/authcheck.sh" "$h" 2>/dev/null)" != ok ]]; then
    echo "eval-live: REFUSING -- no usable credential for host '$h' (claude: CLAUDE_CODE_OAUTH_TOKEN / ANTHROPIC_API_KEY / login; codex: CODEX_API_KEY / ~/.codex/auth.json)" >&2
    exit 2
  fi
done
# W3 pre-flight: a cell whose grader would be refused (agent could write the workdir) is SKIPPED here, before any model call;
# run.sh --preflight is the one decision (the same grade_ok() the real run uses). EVAL_SKIP_GRADER would spend money on cells
# that are never graded: refused outright.
if [[ "${EVAL_SKIP_GRADER:-0}" == 1 ]]; then echo "eval-live: REFUSING -- EVAL_SKIP_GRADER=1 would spend real model calls on cells that are never graded" >&2; exit 2; fi
skipped=0 skiplist=" "
pf="$(mktemp "${TMPDIR:-/tmp}/eval-live-pf.XXXXXX")" || exit 2
for t in ${tasks[@]+"${tasks[@]}"}; do
  for h in $hosts; do
    if ! bash "$here/run.sh" --task "$t" --arm skill --host "$h" --rep 1 --preflight 2>"$pf"; then
      echo "eval-live: SKIP $(basename "$(dirname "$t")")/$(basename "$t") on $h (no model call): $(tail -n 1 "$pf" | cut -c1-240)" >&2
      skipped=$((skipped + 1)); skiplist="$skiplist$h:$t "
    fi
  done
done
rm -f "$pf"
echo "eval-live: pre-flight skipped $skipped cell group(s) (host x task) that could not be graded"
captured=""   # provenance: each host CLI's version is read once for the whole run, when its first cell is about to run (a cell never executes the CLI for it)
for t in ${tasks[@]+"${tasks[@]}"}; do
  for h in $hosts; do
    if [[ "$skiplist" == *" $h:$t "* ]]; then continue; fi
    if [[ " $captured " != *" $h "* ]]; then
      captured="$captured $h"; [[ "$h" == claude || "$h" == codex ]] && python3 -I -B "$here/lib/provenance.py" capture "$EVAL_PROV_CACHE" "$h" 2>/dev/null
    fi
    m=""; [[ "$h" == claude ]] && m="${EVAL_MODEL_CLAUDE:-}"; [[ "$h" == codex ]] && m="${EVAL_MODEL_CODEX:-}"
    r=1
    while (( r <= n )); do
      # keyed by <skill>/<id>, never by the checkout path: the same seed gives the same order anywhere
      for arm in $(python3 -I -B "$here/lib/armorder.py" "$seed" "$(basename "$(dirname "$t")")/$(basename "$t")" "$h" "$r"); do
        [[ " $arms_list " == *" $arm "* ]] || continue
        bash "$here/run.sh" --task "$t" --arm "$arm" --host "$h" --rep "$r" --out "$res" --model "$m" --order-seed "$seed"
        rc=$?
        if [[ $rc -eq 3 ]]; then echo "eval-live: STOP -- host $h cannot run here (credential or sandbox failure, row recorded)" >&2; exit 3; fi
        if [[ $rc -eq 4 ]]; then
          # exit 4 covers several row classes (scrub-failed, credential-in-output, credential-in-kept-files, credential-scan-failed): name the row's
          # own, and ONLY the class (the lowercase-and-dash prefix of its error text, never the rest: a path or a count may follow it)
          cls="$(tail -n 1 "$res" 2>/dev/null | python3 -I -B -c 'import json,re,sys
try: e=json.loads(sys.stdin.read()).get("error")
except Exception: e=None
m=re.match(r"[a-z]+(?:-[a-z]+)*", e) if isinstance(e,str) else None
print(m.group(0) if m else "unknown")' 2>/dev/null)"
          echo "eval-live: STOP -- the credential handling of a cell failed (row error class: ${cls:-unknown}; row recorded; see the run.sh stderr line above)" >&2; exit 4
        fi
        [[ $rc -eq 0 ]] || echo "eval-live: run.sh could not even start $t $h $arm $r (rc $rc)" >&2
      done
      r=$((r + 1))
    done
  done
done
python3 -I -B "$here/report.py" "$res" --markdown | tee "${res%.jsonl}.md"
