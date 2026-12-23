#!/usr/bin/env bash
# pgrep-usable-selftest.sh -- scripts/host-probes/pgrep-usable.sh exits 0 only when pgrep SEES a sentinel child the probe started: a blind lister
# (rc 1 with no output, rc 3 "Cannot get process list", a lister that lists the wrong parent) is NOT usable, a working one is, and the sentinel is
# dead afterwards. Fakes are PATH scripts in a private scratch dir; the working fake answers from a registry of pids its `sleep` wrapper records.
# Provenance: derived from the task "pgrep-usable must prove the lister sees a live child, not accept any rc <= 1" of 2026-12-21.
# provenance: candidate; ttl: 2027-03-21; pinning: true
# Exit: 0 all cases ok - 1 a case failed - 2 cannot run.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
probe="$root/scripts/host-probes/pgrep-usable.sh"
[[ -f "$probe" ]] || { echo "FAIL: missing $probe" >&2; exit 2; }
T="$(mktemp -d "${TMPDIR:-/tmp}/pgrep-usable.XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT
REALSLEEP="$(command -v sleep)"; REALBASH="$(command -v bash)"
CASES=0; FAILED=0
check() { CASES=$((CASES + 1)); if [[ "$2" == "$3" ]]; then printf '  ok   %-84s %s\n' "$1" "$3"; else printf '  FAIL %-84s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED + 1)); fi; }
# shellcheck disable=SC2016 # the fake scripts' text is literal, expanded when THEY run
mkfake() { # mkfake <dir> blind1|blind3|wrongparent|working
  mkdir -p "$1"; : > "$1/reg"
  printf '#!%s\necho "$$ $PPID" >> "%s/reg"\nexec "%s" "$@"\n' "$REALBASH" "$1" "$REALSLEEP" > "$1/sleep"
  case "$2" in
    blind1) printf '#!%s\nexit 1\n' "$REALBASH" > "$1/pgrep" ;;
    blind3) printf '#!%s\necho "pgrep: Cannot get process list" >&2\nexit 3\n' "$REALBASH" > "$1/pgrep" ;;
    wrongparent) printf '#!%s\necho 1\nexit 0\n' "$REALBASH" > "$1/pgrep" ;;
    working) printf '#!%s\n# pgrep -P <pid>: live registry entries whose parent is <pid>. A real pgrep sees a forked child at once; the wrapper registers after its exec, so wait for it.\nfor _ in $(seq 40); do [ -s "%s/reg" ] \&\& break; "%s" 0.05; done\nwant="$2"; rc=1\nwhile read -r pid pp; do [ "$pp" = "$want" ] && kill -0 "$pid" 2>/dev/null && { echo "$pid"; rc=0; }; done < "%s/reg"\nexit $rc\n' "$REALBASH" "$1" "$REALSLEEP" "$1" > "$1/pgrep" ;;
  esac
  chmod +x "$1/sleep" "$1/pgrep"
}
runp() { # runp <fakedir> <probe-file>: exit status of the probe with the fake first on PATH
  PATH="$1:$PATH" bash "$2" >/dev/null 2>&1; echo $?
}
alive_sentinels() { local n=0 pid _pp; while read -r pid _pp; do kill -0 "$pid" 2>/dev/null && n=$((n + 1)); done < "$1/reg"; echo "$n"; }
for k in blind1 blind3 wrongparent working; do mkfake "$T/$k" "$k"; done
check "a blind lister that answers rc 1 with no output is NOT usable" "1" "$(runp "$T/blind1" "$probe")"
check "a lister that fails with rc 3 (Cannot get process list) is NOT usable" "1" "$(runp "$T/blind3" "$probe")"
check "a lister that lists only an unrelated pid is NOT usable" "1" "$(runp "$T/wrongparent" "$probe")"
check "a working lister that sees the sentinel is usable" "0" "$(runp "$T/working" "$probe")"
check "the sentinel is dead after a usable run" "0" "$(alive_sentinels "$T/working")"
check "the sentinel is dead after a blind run" "0" "$(alive_sentinels "$T/blind1")"
check "the working fake did see a registered sentinel (the fake itself is not vacuous)" "1" "$([[ -s "$T/working/reg" ]] && echo 1 || echo 0)"
# MUTATION CASES: one planted change per COPY of the probe; the blind rc-1 fixture must go RED. A mutation whose anchor is not found exactly once, or that leaves
# the copy identical, FAILS loudly (no MUTATION-RED line for it). RED = the real probe says exit 1 AND the mutant says EXACTLY exit 0 (it accepts the blind lister).
mutant() { # mutant <name> <old> <new>
  local m="$T/mut-$1.sh" real mut
  if ! OLD="$2" NEW="$3" SRC="$probe" OUT="$m" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$probe" "$m"; then
    CASES=$((CASES + 1)); FAILED=$((FAILED + 1)); echo "  FAIL [mutation $1]: anchor not found exactly once (or the mutant is identical to the original)"; return 0
  fi
  # hygiene-ok: BASH-N-AS-VALIDATION parse pre-check guarding a mutation, not a verdict
  bash -n "$m" 2>/dev/null || { CASES=$((CASES + 1)); FAILED=$((FAILED + 1)); echo "  FAIL [mutation $1]: the mutant does not parse (a syntax error is not a catch)"; rm -f "$m"; return 0; }
  real="$(runp "$T/blind1" "$probe")"; mut="$(runp "$T/blind1" "$m")"; rm -f "$m"
  CASES=$((CASES + 1))
  if [[ "$real" == 1 && "$mut" == 0 ]]; then echo "MUTATION-RED: $1"; else FAILED=$((FAILED + 1)); echo "  FAIL [mutation $1 not RED] (real=$real want 1, mutant=$mut want exactly 0)"; fi
}
# shellcheck disable=SC2016 # the mutant text is literal shell, not expanded here
# 1. the old rule: any rc <= 1 counts as usable (a blind lister that answers rc 1 passes)
mutant rc-le-1-accepted 'echo "host-probe: pgrep cannot list a live child here' '[ "$rc" -le 1 ] && exit 0; echo "host-probe: pgrep cannot list a live child here'
# 2. the sentinel check always satisfied
mutant sentinel-not-required 'exit 0 ;; esac' 'exit 0 ;; *) exit 0 ;; esac'
echo "pgrep-usable-selftest: $CASES cases, $FAILED failed"
[[ $FAILED -eq 0 ]]
