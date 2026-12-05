#!/usr/bin/env bash
# Live proof (NOT in the hermetic selftest): the real tools over the real unit, in the pinned control image, and two
# mutants of the role showing that ansible-lint and the idempotence gate each go RED. Needs docker; run once, report.
# Usage: infra-ansible-live.sh [unit-dir]
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
unit=${1:-}
if [[ -z $unit ]]; then
  for c in "$here/../infra/ansible" "$here/../../infra/ansible"; do [[ -d $c ]] && { unit=$c; break; }; done
fi
unit=$(cd "$unit" && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/ia-live.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
rc=0
step() { echo "== $*"; }

step "verify (static, yamllint, ansible-lint production, syntax, inventories, lock) + test (idempotence, drift)"
make -C "$unit" verify >"$scratch/verify.log" 2>&1 && echo "verify: ok" || { echo "verify: FAIL"; tail -n 30 "$scratch/verify.log"; rc=1; }
make -C "$unit" test >"$scratch/test.log" 2>&1 && grep -E '^ok:' "$scratch/test.log" || { echo "test: FAIL"; tail -n 30 "$scratch/test.log"; rc=1; }

# Mutant 1: a command without changed_when. Lint must go RED (no-changed-when) on the mutant, GREEN on the control.
cp -R "$unit" "$scratch/m1"
printf '\n- name: Stamp the date\n  ansible.builtin.command: date\n  register: __stamp\n' >>"$scratch/m1/roles/base_hardening/tasks/main.yml"
if make -C "$scratch/m1" lint >"$scratch/m1.log" 2>&1; then echo "mutant lint: GREEN (vacuous!)"; rc=1; else grep -q 'no-changed-when' "$scratch/m1.log" && echo "mutant lint: RED (no-changed-when)" || { echo "mutant lint: RED for another reason"; rc=1; }; fi

# Mutant 2: a template that changes every run. Idempotence must go RED (lint stays green, so only this gate sees it).
cp -R "$unit" "$scratch/m2"
printf '# {{ lookup("pipe", "date +%%s%%N") }}\n' >>"$scratch/m2/roles/base_hardening/templates/sshd-hardening.conf.j2"
if make -C "$scratch/m2" test >"$scratch/m2.log" 2>&1; then echo "mutant idempotence: GREEN (vacuous!)"; rc=1; else grep -q 'not idempotent' "$scratch/m2.log" && echo "mutant idempotence: RED (not idempotent)" || { echo "mutant idempotence: RED for another reason"; tail -n 5 "$scratch/m2.log"; rc=1; }; fi

[[ $rc -eq 0 ]] && echo "infra-ansible-live: ok" || echo "infra-ansible-live: FAIL"
exit $rc
