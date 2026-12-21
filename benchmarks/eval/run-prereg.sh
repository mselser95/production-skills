#!/usr/bin/env bash
# run-prereg.sh -- run a PREREGISTERED two-arm paired A/B (skill vs one external skill set) to its stopping rule, with ONE command, OUTSIDE the agent sandbox.
# Usage: EVAL_LIVE=1 run-prereg.sh <prereg.yaml> --ext-root <dir> [--out <results.jsonl>] [--cap <usd>]
#   --ext-root  the read-only snapshot of the external skill set (the second arm of the prereg, e.g. obra/superpowers @ the pinned commit); or EXT_ROOT=<dir>
#   --out       the append-only results log (default benchmarks/eval/results/<prereg name>.jsonl); every re-run CONTINUES from it
#   --cap       spend cap in USD for the whole prereg (default 62, the prereg's own cap); or RUN_PREREG_CAP
# What it does, in order, each step BEFORE the first model call: refuse without EVAL_LIVE=1; refuse where nested sandbox-exec cannot start (the cells and the
# graders run under it: run this OUTSIDE the agent sandbox); refuse unless lib/prereg.py check passes (every grader digest matches the tree, the tasks, n and
# arms are the prereg's); refuse without a claude credential. Then it takes the prereg's spend ledger (lib/ledger.py: one per prereg, the cap counts what earlier
# runs spent) and loops: lib/prereg_run.py plan reads the log and says RUN <task> <arm> or STOP; run.sh pays the cell; the log's first bytes are re-verified
# after every cell (append-only). It stops on a sequential-McNemar decision at a look, at the end of the pairs, or before a cell that would pass the cap.
# Why not ext-ab.sh: it takes the whole task list at once, gates the WHOLE run's p90 estimate (192 cells) under the cap, and has no look: it cannot stop early.
# Exit: 0 decided (SUPPORTED / NOT SUPPORTED), 10 stopped at the cap with no decision, 2 refused, 3 a cell could not run (credential), 4 the log was not append-only / a cell wrote no row.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
die() { echo "run-prereg: REFUSING -- $*" >&2; exit 2; }
prereg="" out="" cap="${RUN_PREREG_CAP:-62}" ext="${EXT_ROOT:-}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --out) out="${2:-}"; shift 2 || die "--out needs a value" ;;
    --cap) cap="${2:-}"; shift 2 || die "--cap needs a value" ;;
    --ext-root) ext="${2:-}"; shift 2 || die "--ext-root needs a value" ;;
    -*) die "unknown option $1" ;;
    *) [[ -z "$prereg" ]] || die "one prereg only"; prereg="$1"; shift ;;
  esac
done
[[ -n "$prereg" && -f "$prereg" ]] || die "usage: EVAL_LIVE=1 run-prereg.sh <prereg.yaml> --ext-root <dir> [--out <results.jsonl>] [--cap <usd>]"
prereg="$(cd "$(dirname "$prereg")" && pwd)/$(basename "$prereg")"
[[ "$cap" =~ ^[0-9]+([.][0-9]+)?$ ]] || die "bad cap '$cap'"
[[ "${EVAL_LIVE:-0}" == 1 ]] || die "this spends real money: set EVAL_LIVE=1"
[[ "${EVAL_SKIP_GRADER:-0}" != 1 ]] || die "EVAL_SKIP_GRADER=1"
py() { python3 -I -B "$@"; }

# 1. the sandbox: every cell and its grader run under nested sandbox-exec, which cannot start inside another sandbox (the agent's, a container's).
probe="${RUN_PREREG_SANDBOX_PROBE:-}"
if [[ -n "$probe" ]]; then "$probe" >/dev/null 2>&1; probe_rc=$?
else sandbox-exec -p '(version 1)(allow default)' /usr/bin/true >/dev/null 2>&1; probe_rc=$?; fi
(( probe_rc == 0 )) || die "nested sandbox-exec cannot start here (probe rc $probe_rc): you are inside a sandbox. Run this command OUTSIDE it, in your own terminal on the Mac, not through an agent's Bash tool"

# 2. the prereg: digests of every grader file against this tree, the tasks, n and arms (lib/prereg.py check; exit 3 = mismatch)
info_out="$(py "$here/lib/prereg_run.py" info "$prereg")" || die "unreadable prereg"
IFS=$'\t' read -r rel n arms host arm_b est <<<"$info_out"
[[ "$host" == claude ]] || die "the prereg is not for host claude"
py "$here/lib/prereg.py" check "$prereg" --corpus "$here/corpus" --tasks "$rel" --n "$n" --arms "$arms" \
  || die "the prereg does not match this tree (see above): no model call was made. A changed grader is a NEW prereg"
[[ "$arm_b" == ext-* ]] || die "the second arm must be ext-<label>, got '$arm_b'"
[[ -n "$ext" && -d "$ext" ]] || die "no external skill root for arm $arm_b: pass --ext-root <dir> (or EXT_ROOT=<dir>)"
ext="$(cd "$ext" && pwd)"
[[ -n "$out" ]] || out="$here/results/$(basename "$prereg" .yaml).jsonl"
mkdir -p "$(dirname "$out")" || die "cannot create $(dirname "$out")"
touch "$out" || die "cannot open $out"
out="$(cd "$(dirname "$out")" && pwd)/$(basename "$out")"
py "$here/lib/prereg_run.py" plan "$prereg" "$out" --cap "$cap" >/dev/null || die "the prereg or the log cannot be planned (see above)"
[[ "$(bash "$here/lib/authcheck.sh" claude 2>/dev/null 9>&-)" == ok ]] || die "no usable claude credential"

# 3. the spend ledger (one per prereg, keyed by its bytes) and the run lock, as ext-ab.sh does; run.sh refuses a real-corpus cell without a begun run
EVAL_PROV_CACHE="$(mktemp "${TMPDIR:-/tmp}/eval-prov.XXXXXX")" || exit 2
export EVAL_PROV_CACHE
ledger="" token="" sp0=0
finish() {
  rm -f "$EVAL_PROV_CACHE"
  if [[ -n "$token" && -n "$ledger" ]]; then
    fin="$(py "$here/lib/prereg_run.py" spent "$prereg" "$out" 2>/dev/null)" || fin="$(py -c 'import sys;print(float(sys.argv[1])+float(sys.argv[2]))' "$sp0" "$cap")"
    py "$here/lib/ledger.py" end "$ledger" "$token" "$sp0" "$fin" || echo "run-prereg: WARNING could not record the run end (the run counts at its cap)" >&2
    py "$here/lib/ledger.py" watermark "$ledger" || echo "run-prereg: WARNING could not update benchmarks/eval/spend-watermarks.tsv (commit it with the results)" >&2
    token=""
  fi
}
trap finish EXIT
ledger="$(py "$here/lib/ledger.py" path "$prereg")" || exit 2
exec 9>>"${ledger%.jsonl}.lock" || die "cannot open the spend lock"
py "$here/lib/ledger.py" lock "$ledger" || die "another run of this prereg holds the spend lock"
sp0="$(py "$here/lib/prereg_run.py" spent "$prereg" "$out")" || exit 2
prior="$(py "$here/lib/ledger.py" prior "$ledger" "$cap" 9>&-)" || die "the spend ledger is unreadable or tampered"
offset="$(py -c 'import sys;print("%.4f" % max(0.0, float(sys.argv[1]) - float(sys.argv[2])))' "$prior" "$sp0")"   # spent by earlier runs that this log does not hold
token="$(py "$here/lib/ledger.py" begin "$ledger" "$out" "$sp0" "${est:-0}" "$cap")"
[[ -n "$token" ]] || die "the run start could not be recorded in $ledger"
export EVAL_EXTAB_TOKEN="$token" EVAL_SPEND_LEDGER="$ledger"
py "$here/lib/provenance.py" capture "$EVAL_PROV_CACHE" claude 2>/dev/null 9>&-
snap_out="$(py "$here/lib/prereg_run.py" prefix snap "$out")"
read -r snap_size snap_sha <<<"$snap_out"
echo "run-prereg: $(basename "$prereg"), log $out ($snap_size bytes already there), cap USD $cap, spent before this run USD $prior"

# 4. the loop: plan from the log, pay one cell, verify the log only grew
while :; do
  line="$(py "$here/lib/prereg_run.py" plan "$prereg" "$out" --cap "$cap" --offset "$offset" 9>&-)" || { echo "run-prereg: ABORT -- plan failed" >&2; exit 4; }
  IFS=$'\t' read -r verb a b c <<<"$line"
  if [[ "$verb" == STOP ]]; then
    echo "$b"
    [[ "$a" == CAP ]] && exit 10
    exit 0
  fi
  [[ "$verb" == RUN ]] || { echo "run-prereg: ABORT -- unreadable plan: $line" >&2; exit 4; }
  task="$here/corpus/$a" arm="$b" rep="$c"
  env_root=(); [[ "$arm" == "$arm_b" ]] && env_root=(EVAL_SKILLS_ROOT="$ext")
  size0="$(wc -c <"$out")"
  echo "run-prereg: cell $a $arm rep $rep"
  env ${env_root[@]+"${env_root[@]}"} bash "$here/run.sh" --task "$task" --arm "$arm" --host claude --rep "$rep" --out "$out" --model "${EVAL_MODEL_CLAUDE:-}" --order-seed "run-prereg" 9>&-
  rc=$?
  snap="$(py "$here/lib/prereg_run.py" prefix check "$out" "$snap_size" "$snap_sha")" || { echo "run-prereg: ABORT -- the results log is not append-only: its first $snap_size bytes changed" >&2; exit 4; }
  read -r snap_size snap_sha <<<"$snap"
  if [[ $rc -eq 3 || $rc -eq 4 ]]; then echo "run-prereg: STOP -- run.sh rc $rc (credential or sandbox), row recorded" >&2; exit 3; fi
  [[ "$(wc -c <"$out")" -gt "$size0" ]] || { echo "run-prereg: ABORT -- run.sh (rc $rc) wrote no row for $a $arm: not looping on it" >&2; exit 4; }
done
