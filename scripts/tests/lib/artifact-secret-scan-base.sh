#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# artifact-secret-scan-selftest shared prelude: scanner/gitleaks resolution, the scratch dir, the process-group timeout `tmo` and the check/run helpers. Needs `ROOT` and `here` set by the caller. Sourced (never run) by artifact-secret-scan-selftest.sh and artifact-secret-scan-slow-selftest.sh; the lines are moved unchanged from the single selftest.
# shellcheck disable=SC2034 # the variables here are the sourcing selftests' (and read by them), not this file's
SCAN="${ARTIFACT_SCAN:-$ROOT/scripts/artifact-secret-scan.sh}"
WF="${PR_WORKFLOW:-$ROOT/.github/workflows/pr.yaml}"
GL="${GITLEAKS:-$(command -v gitleaks || true)}"
[[ -z "$GL" && -x "$(go env GOPATH 2>/dev/null)/bin/gitleaks" ]] && GL="$(go env GOPATH)/bin/gitleaks"
if [[ -z "$GL" ]]; then
  if [[ "${REQUIRE_GITLEAKS:-}" == 1 ]]; then echo "FAIL: gitleaks not found and REQUIRE_GITLEAKS=1" >&2; exit 1; fi
  echo "SKIP: gitleaks not installed (REQUIRE_GITLEAKS=1 makes this a failure)"; exit 0
fi
export GITLEAKS="$GL"
# shellcheck source=gitleaks-pin-check.sh
# shellcheck source-path=SCRIPTDIR
. "$(dirname "${BASH_SOURCE[0]}")/gitleaks-pin-check.sh"   # exit 2 unless GL is the repo pin
# T is "$T0/scripts": a mutant written into it (mut/mrun, the direct $T/mut-*.sh writers) runs beside the SAME siblings the real scanner resolves through "$here/" (pinned-tool.sh, fetch-pinned.sh, ... whichever the scanner names; none on a branch whose scanner names none) and "$T0/benchmarks" (pinned-tool.sh reads ../benchmarks/tool-pins.tsv), so a mutant behaves like the scanner and not like a scanner moved out of its tree
T0="$(mktemp -d)"; trap 'rm -rf "$T0"' EXIT; T="$T0/scripts"; mkdir "$T"; ln -s "$ROOT/benchmarks" "$T0/benchmarks"
for _h in $(grep -o '\$here/[A-Za-z0-9._-]*' "$SCAN" | sed 's|^\$here/||' | sort -u); do [[ -f "$(dirname "$SCAN")/$_h" ]] && ln -s "$(cd "$(dirname "$SCAN")" && pwd)/$_h" "$T/$_h"; done
# every scanner invocation runs under a hard wall-time limit that kills its WHOLE process group (a scanner whose parent died keeps running for hours otherwise)
PY3="$(command -v python3)"; TMO="$T/tmo.py"
cat > "$TMO" <<'PY'
import sys, os, signal, subprocess, time
secs, cmd = float(sys.argv[1]), sys.argv[2:]
p = subprocess.Popen(cmd, start_new_session=True)
try:
    rc = p.wait(timeout=secs)
except subprocess.TimeoutExpired:
    rc = 124
def kill():
    try:
        os.killpg(p.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):   # darwin: EPERM on a group whose members are exiting/zombie = already going away
        pass
def gone():
    try:
        os.killpg(p.pid, 0)
    except ProcessLookupError:
        return True
    except PermissionError:   # exiting/zombie members: still going away, keep polling to the deadline
        return False
    return False
kill()
p.wait()   # reap the leader (killed above, or already exited)
t = time.time() + 10
while time.time() < t and not gone():   # bounded: the group is gone once the kernel has reaped every member
    kill(); time.sleep(0.05)
sys.exit(rc)
PY
tmo() { "$PY3" -I "$TMO" "${TMO_S:-420}" "$@"; }
n=0; fail=0
check() { n=$((n+1)); if [[ "$2" != 0 ]]; then echo "FAIL: $1" >&2; fail=$((fail+1)); fi; }
rnd() { LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c "$1"; }
run() { tmo bash "$SCAN" "$@" >"$T/out" 2>"$T/err"; echo $? > "$T/rc"; }
rc_is() { [[ "$(cat "$T/rc")" == "$1" ]]; }
