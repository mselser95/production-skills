#!/usr/bin/env bash
# rabbitmq-check.sh - hermetic static gate for the broker-rabbitmq module. No docker, no network:
# one python3 process (rabbitmq_check.py) reads comment-stripped files.
# Usage: bash scripts/rabbitmq-check.sh [--manifest] [module-dir]   (default: the directory above scripts/)
# --manifest: also validate module.json (module tree only: the assembler never places it; the Makefile does not pass it).
# Prints `RED <rule>: <why>` per violation and `rabbitmq-check: FAIL <n>`; exit 1 when n > 0.
set -uo pipefail
manifest=""; dir=""
for a in "$@"; do if [ "$a" = "--manifest" ]; then manifest=--manifest; else dir=$a; fi; done
root=$(cd "${dir:-$(dirname "${BASH_SOURCE[0]}")/..}" && pwd)
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
fails=0
py_rc=0
res=$(python3 -I -B "$here/rabbitmq_check.py" "$root" $manifest 2>&1) || py_rc=$?
reds=0
if [ -n "$res" ]; then
  while IFS= read -r line; do
    echo "$line"
    case "$line" in "RED "*) reds=$((reds+1));; esac
  done <<< "$res"
fi
fails=$reds
# an assembled monorepo: its units list (flow or block entries) must carry this unit
if [ -f "$root/repo.yaml" ]; then
  ru_rc=0; ru_err=$(python3 -I -B "$here/repo_units.py" "$root/repo.yaml" id=rabbitmq kind=broker language=rabbitmq path=rabbitmq 2>&1) || ru_rc=$?
  case "$ru_rc" in
    0) ;;
    1) echo "RED repo-yaml: repo.yaml has no unit rabbitmq (broker/rabbitmq, path rabbitmq)"; fails=$((fails+1));;
    *) echo "RED repo-yaml: repo.yaml refused: $ru_err"; fails=$((fails+1));;
  esac
fi
# a crash (traceback) or a non-0/1 exit is a failure, never a silent green
if [ "$py_rc" -gt 1 ] || { [ "$py_rc" -eq 1 ] && [ "$reds" -eq 0 ]; }; then
  echo "RED check: rabbitmq_check.py exited $py_rc without a RED line (crash)"
  fails=$((fails+1))
fi
echo "rabbitmq-check: FAIL $fails"
[ "$fails" -eq 0 ]
