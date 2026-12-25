#!/usr/bin/env bash
# stress-suite.sh <suite> [--runs N] [--noise K] [--only CASES] -- run a selftest suite N times beside K CPU-burning noise processes, to expose
# the concurrency / timing flakes that only show under load (Shaker, ICSME 2020; notes/papers/2026-12-16-flaky-tests-under-load.md). It replaces
# hand-started busy-loops: on 2026-12-16 one agent left 32 orphaned `perl -e 1 while 1` that held the host at load ~250 for hours.
# The noise is OWNED by this script: each process in its own process group (set -m), killed by an EXIT/INT/TERM trap, and VERIFIED gone at
# exit; a survivor fails the run (rc 3). The verdict is each run's exit status and a process-state check -- never elapsed time (EVENT-NOT-CLOCK;
# the bounded poll below is a hang guard). The suite sees STRESS_NOISE=K, STRESS_RUN=i and, with --only, STRESS_ONLY=CASES.
# Test hooks: STRESS_PIDFILE (noise pids are written there), STRESS_KILL (the kill command, default kill; a selftest swaps it to simulate an
# unkillable child), STRESS_NOISE_CMD (the burner, default perl -e '1 while 1').
# provenance: candidate; ttl: 2027-03-16; pinning: true
# Exit: 0 every run passed, no noise survived - 1 a run failed - 2 usage - 3 a noise process survived (or INT 130 / TERM 143).
# shellcheck disable=SC2329  # the functions run from traps and command substitutions shellcheck cannot trace
set -uo pipefail
usage() { echo "usage: scripts/stress-suite.sh <suite file> [--runs N] [--noise K] [--only CASES]" >&2; exit 2; }
suite=${1:-}; [[ -n "$suite" && "$suite" != -* ]] || usage; shift
runs=5; noise=4; only=""
while (( $# )); do
  case "$1" in
    --runs) runs=${2:-}; shift 2 || usage ;;
    --noise) noise=${2:-}; shift 2 || usage ;;
    --only) only=${2:-}; shift 2 || usage ;;
    *) usage ;;
  esac
done
[[ "$runs" =~ ^[1-9][0-9]*$ && "$noise" =~ ^[0-9]+$ ]] || usage
[[ -f "$suite" ]] || { echo "stress-suite: no such suite: $suite" >&2; exit 2; }
killcmd=${STRESS_KILL:-kill}
logs=$(mktemp -d "${TMPDIR:-/tmp}/stress-suite.XXXXXX") || exit 2
npids=(); spid=""; surv=""; cleaned=""
alive() { local s; s=$(ps -o stat= -p "$1" 2>/dev/null | tr -d ' '); [[ -n "$s" && "$s" != Z* ]]; }
signal_all() {  # $1 = signal; the whole group of every noise process and of the running suite
  local p
  for p in "${npids[@]:-}" "$spid"; do [[ -n "$p" ]] && { "$killcmd" "-$1" -- "-$p" 2>/dev/null || "$killcmd" "-$1" "$p" 2>/dev/null; }; done
  return 0
}
survivors() { local p out=""; for p in "${npids[@]:-}" "$spid"; do [[ -n "$p" ]] && alive "$p" && out="$out $p"; done; echo "${out# }"; }
cleanup() {
  [[ -n "$cleaned" ]] && return 0; cleaned=1
  signal_all TERM; signal_all KILL
  local i; for ((i = 0; i < 100; i++)); do [[ -z "$(survivors)" ]] && break; sleep 0.05; done   # hang guard: the verdict is the process state below
  surv=$(survivors)
  local p; for p in "${npids[@]:-}" "$spid"; do [[ -n "$p" ]] && ! alive "$p" && wait "$p" 2>/dev/null; done
  return 0
}
finish() {
  cleanup; rm -rf "$logs"
  [[ -z "$surv" ]] || { echo "stress-suite: FAIL noise survived: $surv" >&2; exit 3; }  # SURVIVOR-CHECK
}
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
set -m
: > "${STRESS_PIDFILE:-/dev/null}" 2>/dev/null || true
for ((i = 0; i < noise; i++)); do
  if [[ -n "${STRESS_NOISE_CMD:-}" ]]; then bash -c "$STRESS_NOISE_CMD" </dev/null >/dev/null 2>&1 & else perl -e '1 while 1' </dev/null >/dev/null 2>&1 & fi
  npids+=("$!"); echo "$!" >> "${STRESS_PIDFILE:-/dev/null}"
done
pass=0; fail=0; failed=()
for ((r = 1; r <= runs; r++)); do
  STRESS_NOISE=$noise STRESS_RUN=$r STRESS_ONLY=$only bash "$suite" </dev/null > "$logs/run-$r.log" 2>&1 &
  spid=$!
  wait "$spid"; rc=$?
  spid=""
  if (( rc == 0 )); then pass=$((pass + 1)); else fail=$((fail + 1)); failed+=("$r"); fi
done
echo "stress-suite: $suite runs=$runs noise=$noise pass=$pass fail=$fail"
for r in "${failed[@]:-}"; do [[ -n "$r" ]] && { echo "--- FAILED run $r (last 40 lines)"; tail -n 40 "$logs/run-$r.log"; }; done
(( fail == 0 )) || exit 1
exit 0
