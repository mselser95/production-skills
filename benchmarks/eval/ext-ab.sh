#!/usr/bin/env bash
# ext-ab.sh -- the paid head-to-head of OUR skill against third-party skill sets, claude host only (its --max-budget-usd is the per-cell cap).
# Usage: EVAL_LIVE=1 ext-ab.sh <out.jsonl> <cap-usd> <n-reps> <label=root>... -- <task-dir>...
#   arms run per task and rep: skill (ours, repo root), bare, and ext-<label> for every label=root (a read-only third-party snapshot,
#   installed as skills only by lib/extinstall.py). The cell that would take the spend past <cap-usd> (spent + that task's max_budget_usd)
#   is NOT started: the loop ends and says so. Arm order is rotated per task/rep so no arm always goes first. The grader is unchanged.
set -uo pipefail
# the host CLI's version is captured once per run (lib/provenance.py), not once per cell
EVAL_PROV_CACHE="$(mktemp "${TMPDIR:-/tmp}/eval-prov.XXXXXX")" || exit 2
export EVAL_PROV_CACHE
ledger="" token="" sp0=0
# the cumulative spend ledger (lib/ledger.py): a run that began is ended here whatever way ext-ab exits, with what THIS run spent
finish() {
  rm -f "$EVAL_PROV_CACHE"
  if [[ -n "$token" && -n "$ledger" ]]; then
    # if the spend cannot be read the run is recorded at its CAP (final = start + cap), never at delta 0
    fin="$(spent 2>/dev/null)" || fin="$(python3 -I -B -c 'import sys;print(float(sys.argv[1])+float(sys.argv[2]))' "$sp0" "$cap" 2>/dev/null)" || fin=""
    if [[ -z "$fin" ]]; then fin="1000000000"; fi
    python3 -I -B "$here/lib/ledger.py" end "$ledger" "$token" "$sp0" "$fin" || echo "ext-ab: WARNING could not record the run end in $ledger (the run counts at its cap)" >&2
    # the tracked high-water mark (spend-watermarks.tsv): raised to this prereg's cumulative spend; COMMIT it with the run's results (an empty state dir cannot then reset the spend)
    python3 -I -B "$here/lib/ledger.py" watermark "$ledger" || echo "ext-ab: WARNING could not update the spend watermark (benchmarks/eval/spend-watermarks.tsv)" >&2
    token=""
  fi
}
trap finish EXIT
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[[ "${EVAL_LIVE:-0}" == 1 ]] || { echo "ext-ab: REFUSING -- this spends real money (EVAL_LIVE=1)" >&2; exit 2; }
[[ "${EVAL_SKIP_GRADER:-0}" != 1 ]] || { echo "ext-ab: REFUSING -- EVAL_SKIP_GRADER=1" >&2; exit 2; }
out="${1:-}" cap="${2:-}" n="${3:-}"; shift 3 || { echo "usage: ext-ab.sh <out.jsonl> <cap-usd> <n> <label=root>... -- <task-dir>..." >&2; exit 2; }
[[ "$cap" =~ ^[0-9]+([.][0-9]+)?$ && "$n" =~ ^[0-9]+$ ]] || { echo "ext-ab: bad cap/n" >&2; exit 2; }
labels=() roots=()
while [[ $# -gt 0 && "$1" != -- ]]; do
  [[ "$1" =~ ^([a-z0-9]+(-[a-z0-9]+)*)=(/.+)$ ]] || { echo "ext-ab: bad label=root '$1'" >&2; exit 2; }
  [[ -d "${BASH_REMATCH[3]}" ]] || { echo "ext-ab: no such root ${BASH_REMATCH[3]}" >&2; exit 2; }
  labels+=("${BASH_REMATCH[1]}"); roots+=("${BASH_REMATCH[3]}"); shift
done
shift || true
tasks=("$@"); (( ${#tasks[@]} )) || { echo "ext-ab: no tasks" >&2; exit 2; }
# a cell with a missing/None cost (a timeout records None) is NOT free: lib/spent.py counts it at its task's max_budget_usd and logs `cost-unknown`
caps=(); for t in "${tasks[@]}"; do cb="$(python3 -I -B "$here/lib/jget.py" "$t/task.json" max_budget_usd)" || exit 2; caps+=("$(basename "$t")=$cb"); done
spent() { python3 -I -B "$here/lib/spent.py" "$out" "${caps[@]}" 9>&-; }   # every child closes the lock fd (9>&-): only this shell may hold the run lock
arms=(skill bare); for l in "${labels[@]}"; do arms+=("ext-$l"); done
# PREREGISTRATION (rule 3, lib/prereg.py): a paid run over tasks of the REAL corpus needs EVAL_PREREG=<prereg.yaml> (host claude, the run's tasks and n, its
# arms among ours, grader digests matching the current graders), checked BEFORE any model call. Throwaway task dirs (the selftests') are exempt.
real_corpus="$(cd "$here/corpus" 2>/dev/null && pwd -P)"; prereg_req=0
for t in "${tasks[@]}"; do case "$(cd "$t" 2>/dev/null && pwd -P)" in "$real_corpus"/*) prereg_req=1 ;; esac; done
if (( prereg_req )); then
  [[ -n "${EVAL_PREREG:-}" ]] || { echo "ext-ab: REFUSING -- no preregistration: set EVAL_PREREG=<prereg.yaml> (hypothesis, contrast, arms, tasks, n and grader digests, written before the first live call)" >&2; exit 2; }
  [[ "$(python3 -I -B "$here/lib/prereg.py" get "$EVAL_PREREG" host 2>/dev/null)" == claude ]] || { echo "ext-ab: REFUSING -- the preregistration is missing or not for host claude" >&2; exit 2; }
  rel=""; for t in "${tasks[@]}"; do rel="${rel:+$rel,}$(basename "$(dirname "$(cd "$t" && pwd -P)")")/$(basename "$t")"; done
  python3 -I -B "$here/lib/prereg.py" check "$EVAL_PREREG" --corpus "$here/corpus" --tasks "$rel" --n "$n" --arms "$(IFS=,; echo "${arms[*]}")" \
    || { echo "ext-ab: REFUSING -- the preregistration does not cover this run (see above); no model call was made" >&2; exit 2; }
  # COST GATE: the p90 estimate (estimate_cost.py, from EVAL_COST_HISTORY = a past results.jsonl) must fit the run's cap; no history / no estimate = refused
  [[ -n "${EVAL_COST_HISTORY:-}" ]] || { echo "ext-ab: REFUSING -- set EVAL_COST_HISTORY=<past results.jsonl>: the run's cost estimate cannot be computed" >&2; exit 2; }
  # ONE ledger per prereg (keyed by the sha256 of the prereg's BYTES in one central state dir, never by its path or <out.jsonl>): a new <out.jsonl> cannot reset what the prereg has spent.
  # gate: prior_spend(ledger) + p90 estimate <= cap. A missing ledger is 0 only for the prereg's first run; a deleted one (marker present) is refused.
  ledger="$(python3 -I -B "$here/lib/ledger.py" path "$EVAL_PREREG")" || exit 2   # content key: a copy, hard link or any spelling of the prereg is ONE ledger (lib/ledger.py)
  # the run's exclusive lock (fd 9, inherited by run.sh): held from the gate check through the run's end; a second concurrent run is REFUSED
  exec 9>>"${ledger%.jsonl}.lock" || { echo "ext-ab: REFUSING -- cannot open the spend lock" >&2; exit 2; }
  python3 -I -B "$here/lib/ledger.py" lock "$ledger" || { echo "ext-ab: REFUSING -- the spend ledger lock of this preregistration is held or unusable; no model call was made" >&2; exit 2; }
  estf="$(mktemp "${TMPDIR:-/tmp}/eval-est.XXXXXX")" || exit 2
  maxcb="$(printf '%s\n' "${caps[@]}" | sed 's/.*=//' | sort -g | tail -n 1)"
  python3 -I -B "$here/estimate_cost.py" gate "$EVAL_PREREG" "$EVAL_COST_HISTORY" --run-cap "$cap" --arms "${#arms[@]}" --cap "${maxcb:-2.0}" --ledger "$ledger" --est-file "$estf" >&2 9>&- \
    || { rm -f "$estf"; echo "ext-ab: REFUSING -- the cost estimate does not fit the cap USD $cap; no model call was made" >&2; exit 2; }
  sp0="$(spent 2>/dev/null)" || sp0=0
  token="$(python3 -I -B "$here/lib/ledger.py" begin "$ledger" "$out" "$sp0" "$(cat "$estf")" "$cap")"; rm -f "$estf"
  [[ -n "$token" ]] || { echo "ext-ab: REFUSING -- the run start could not be recorded in $ledger" >&2; exit 2; }
  export EVAL_EXTAB_TOKEN="$token" EVAL_SPEND_LEDGER="$ledger"   # run.sh refuses a real-corpus cell without a begun run of this ledger
fi
[[ "$(bash "$here/lib/authcheck.sh" claude 2>/dev/null 9>&-)" == ok ]] || { echo "ext-ab: REFUSING -- no usable claude credential" >&2; exit 2; }
python3 -I -B "$here/lib/provenance.py" capture "$EVAL_PROV_CACHE" claude 2>/dev/null 9>&-   # the CLI's version, read once for the whole run
echo "ext-ab plan: ${#tasks[@]} task(s) x arms [${arms[*]}] x $n rep(s) = $(( ${#tasks[@]} * ${#arms[@]} * n )) cell(s), cap USD $cap, results $out"
i=0
for t in "${tasks[@]}"; do
  tb="$(python3 -I -B "$here/lib/jget.py" "$t/task.json" max_budget_usd)" || exit 2
  for ((r = 1; r <= n; r++)); do
    k=${#arms[@]}
    for ((j = 0; j < k; j++)); do
      arm="${arms[$(( (i + j) % k ))]}"
      sp="$(spent)"
      if python3 -I -B -c 'import sys;sys.exit(0 if float(sys.argv[1])+float(sys.argv[2])<=float(sys.argv[3]) else 1)' "$sp" "$tb" "$cap"; then :; else
        echo "ext-ab: STOP -- spent USD $sp + this cell's cap USD $tb would pass USD $cap; not started: $(basename "$t") $arm rep $r" >&2; echo "spent=$sp"; exit 0; fi
      env_root=()
      if [[ "$arm" == ext-* ]]; then for ((q = 0; q < ${#labels[@]}; q++)); do [[ "$arm" == "ext-${labels[$q]}" ]] && env_root=(EVAL_SKILLS_ROOT="${roots[$q]}"); done; fi
      env ${env_root[@]+"${env_root[@]}"} bash "$here/run.sh" --task "$t" --arm "$arm" --host claude --rep "$r" --out "$out" --model "${EVAL_MODEL_CLAUDE:-}" --order-seed "ext-ab" 9>&-   # 9>&-: an orphaned grandchild of run.sh must not keep a crashed run's lock (and token) alive
      rc=$?
      if [[ $rc -eq 3 || $rc -eq 4 ]]; then echo "ext-ab: STOP -- run.sh rc $rc (credential or sandbox), row recorded" >&2; exit "$rc"; fi
      [[ $rc -eq 0 ]] || echo "ext-ab: run.sh could not start $t $arm $r (rc $rc)" >&2
    done
    i=$((i + 1))
  done
done
echo "spent=$(spent)"
