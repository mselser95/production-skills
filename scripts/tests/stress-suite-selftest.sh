#!/usr/bin/env bash
# stress-suite-selftest.sh -- scripts/stress-suite.sh catches a suite that flakes only under noise, and NEVER leaves a noise process behind:
# not after a normal run, not after INT or TERM mid-run, and it FAILS when a noise child cannot be killed. Deterministic: the fake suite
# fails when it sees the STRESS_NOISE marker, and waits on a ready-file, never on time (EVENT-NOT-CLOCK; the bounded loops are hang guards).
# STRESS=<file> swaps the script under test; the last cases run it with the trap and with the survivor check removed and demand RED.
# provenance: candidate; ttl: 2027-03-16; pinning: true
# Exit: 0 all cases ok - 1 a case failed - 2 cannot run.
# shellcheck disable=SC2329  # the functions run from traps and command substitutions shellcheck cannot trace
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="${STRESS:-$root/scripts/stress-suite.sh}"
[[ -f "$S" ]] || { echo "FAIL: missing $S" >&2; exit 2; }
T="$(mktemp -d "${TMPDIR:-/tmp}/stress-selftest.XXXXXX")" || exit 2
export TMPDIR="$T"
killpids() { local f p; for f in "$@"; do [[ -f "$f" ]] && while read -r p; do [[ -n "$p" ]] && { kill -KILL -- "-$p" 2>/dev/null; kill -KILL "$p" 2>/dev/null; }; done < "$f"; done; return 0; }
trap 'killpids "$T"/*.pids "$T"/*.ready; rm -rf "$T"' EXIT
CASES=0; FAILED=0
check() { CASES=$((CASES + 1)); if [[ "$2" == "$3" ]]; then printf '  ok   %-84s %s\n' "$1" "$3"; else printf '  FAIL %-84s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED + 1)); fi; }
alive() { local s; s=$(ps -o stat= -p "$1" 2>/dev/null | tr -d ' '); [[ -n "$s" && "$s" != Z* ]]; }
nalive() { local f=$1 p n=0; while read -r p; do [[ -n "$p" ]] && alive "$p" && n=$((n + 1)); done < "$f"; echo "$n"; }
# fake suites
cat > "$T/flaky.sh" <<'EOS'
#!/usr/bin/env bash
[[ "${STRESS_NOISE:-0}" == 0 ]] || { echo "flake: saw noise marker, run ${STRESS_RUN:-?}"; exit 1; }
echo "ok"
EOS
cat > "$T/green.sh" <<'EOS'
#!/usr/bin/env bash
[[ -z "${EXPECT_ONLY:-}" || "${STRESS_ONLY:-}" == "$EXPECT_ONLY" ]] || { echo "only=${STRESS_ONLY:-} expected $EXPECT_ONLY"; exit 1; }; exit 0
EOS
cat > "$T/hang.sh" <<'EOS'
#!/usr/bin/env bash
 echo $$ > "$READY"; for ((i = 0; i < 600; i++)); do sleep 0.5; done   # hang guard: the case kills this suite by signal
EOS
# 1. noise-only flake is caught
out=$(bash "$S" "$T/flaky.sh" --runs 3 --noise 2 2>&1); rc=$?
check "noise-only flake: rc 1" 1 "$rc"
check "noise-only flake: fail count reported" yes "$(grep -q 'pass=0 fail=3' <<<"$out" && echo yes || echo no)"
check "noise-only flake: failing log shown" yes "$(grep -q 'flake: saw noise marker' <<<"$out" && echo yes || echo no)"
out=$(bash "$S" "$T/flaky.sh" --runs 3 --noise 0 2>&1); rc=$?
check "same suite without noise: rc 0 (the noise is the cause)" 0 "$rc"
# 2. green run, --only passes through, no survivor after a normal exit
rm -f "$T/n.pids"; out=$(EXPECT_ONLY=a,b STRESS_PIDFILE="$T/n.pids" bash "$S" "$T/green.sh" --runs 2 --noise 3 --only a,b 2>&1); rc=$?
check "green suite: rc 0" 0 "$rc"
check "green suite: --only reaches the suite, 3 noise pids recorded" 3 "$(grep -c . "$T/n.pids")"
check "normal exit: no noise left" 0 "$(nalive "$T/n.pids")"
# usage
bash "$S" >/dev/null 2>&1; check "no suite: rc 2" 2 "$?"
bash "$S" "$T/green.sh" --runs 0 >/dev/null 2>&1; check "--runs 0: rc 2" 2 "$?"
# 3. INT / TERM mid-run
sigcase() {  # $1 script $2 signal $3 label -> echoes noise alive after the signal
  local sc=$1 sig=$2 lab=$3 pf="$T/$3.pids" sp
  rm -f "$T/$lab.ready" "$pf"
  ( set -m; READY="$T/$lab.ready" STRESS_PIDFILE="$pf" perl -e '$SIG{INT}="DEFAULT"; $SIG{TERM}="DEFAULT"; exec @ARGV' bash "$sc" "$T/hang.sh" --runs 1 --noise 3 >/dev/null 2>&1 & echo $! > "$T/$lab.sp"; wait )  &
  local w=$!
  for ((i = 0; i < 400; i++)); do [[ -f "$T/$lab.ready" ]] && break; kill -0 "$w" 2>/dev/null || break; sleep 0.05; done   # READY event or the launcher dying, not a duration
  [[ -f "$T/$lab.ready" ]] || { echo "noready"; return; }
  sp=$(cat "$T/$lab.sp"); kill "-$sig" "$sp" 2>/dev/null
  for ((i = 0; i < 200; i++)); do alive "$sp" || break; sleep 0.05; done
  wait "$w" 2>/dev/null
  nalive "$pf"
}
check "INT mid-run: no noise process remains" 0 "$(sigcase "$S" INT int)"
check "TERM mid-run: no noise process remains" 0 "$(sigcase "$S" TERM term)"
# 4. unkillable noise child -> the script FAILS
rm -f "$T/u.pids"; STRESS_KILL=true STRESS_PIDFILE="$T/u.pids" bash "$S" "$T/green.sh" --runs 1 --noise 2 >"$T/u.out" 2>&1; rc=$?
check "unkillable noise: script fails rc 3" 3 "$rc"
check "unkillable noise: survivor named" yes "$(grep -q 'noise survived' "$T/u.out" && echo yes || echo no)"
killpids "$T/u.pids"
# 5. mutations of the script under test must go RED
if [[ -z "${STRESS:-}" ]]; then
  sed '/^trap /d' "$S" > "$T/no-trap.sh"
  sed '/# SURVIVOR-CHECK/d' "$S" > "$T/no-surv.sh"
  _f=$FAILED
  check "MUT drop the trap: the INT orphan case sees survivors" yes "$([[ "$(sigcase "$T/no-trap.sh" INT mutint)" != 0 ]] && echo yes || echo no)"
  (( FAILED == _f )) && echo "MUTATION-RED: drop-trap"
  killpids "$T/mutint.pids" "$T/mutint.ready"
  rm -f "$T/mu.pids"; STRESS_KILL=true STRESS_PIDFILE="$T/mu.pids" bash "$T/no-surv.sh" "$T/green.sh" --runs 1 --noise 2 >/dev/null 2>&1; rc=$?
  _f=$FAILED
  check "MUT drop the survivor check: the unkillable case sees rc 0 (RED)" 0 "$rc"
  (( FAILED == _f )) && echo "MUTATION-RED: drop-survivor-check"
  killpids "$T/mu.pids"
fi
echo "$CASES ok, $FAILED failed"
(( FAILED == 0 )) || exit 1
