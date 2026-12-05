#!/usr/bin/env bash
# Idempotence + drift gate. Runs INSIDE the control container, against that container (local connection).
#   ci/idempotence.sh run <playbook> <inventory>   run twice; run 2 must report changed=0 failed=0 unreachable=0;
#                                                  then run --check --diff after a manual edit: it MUST report changed>=1
#   ci/idempotence.sh assert-recap <file> [--expect-changes]
# The recap parse is separate so the selftest can drive it with fixtures (no container).
set -euo pipefail

# Prints "<changed-total> <bad-total>" over every host line of a PLAY RECAP.
recap_totals() {
  awk '/^[^ ].* : ok=[0-9]+/ {
         for (i = 1; i <= NF; i++) {
           if ($i ~ /^changed=/) { sub(/changed=/, "", $i); c += $i }
           if ($i ~ /^(failed|unreachable)=/) { sub(/^[a-z]+=/, "", $i); b += $i }
         }
         n++
       }
       END { if (n == 0) { print "none none" } else { print c + 0, b + 0 } }' "$1"
}

assert_recap() {
  local file=$1 expect=${2:-} totals changed bad
  totals=$(recap_totals "$file")
  changed=${totals% *}
  bad=${totals#* }
  if [[ $changed == none ]]; then echo "FAIL: no PLAY RECAP host line found in $file"; return 1; fi
  if [[ $bad -ne 0 ]]; then echo "FAIL: failed/unreachable total is $bad"; return 1; fi
  if [[ $expect == --expect-changes ]]; then
    [[ $changed -ge 1 ]] || { echo "FAIL: drift run reported changed=0 (the drift detector is blind)"; return 1; }
    echo "ok: drift detected (changed=$changed)"
  else
    [[ $changed -eq 0 ]] || { echo "FAIL: not idempotent, changed=$changed on the second run"; return 1; }
    echo "ok: second run changed=0"
  fi
}

run_gate() {
  local playbook=$1 inventory=$2
  out=$(mktemp -d)
  trap 'rm -rf "$out"' EXIT
  export IA_API_TOKEN=dummy-token-for-idempotence-run
  ansible-playbook -i "$inventory" "$playbook" >"$out/run1.log" 2>&1 || { tail -n 40 "$out/run1.log"; echo "FAIL: first run"; return 1; }
  ansible-playbook -i "$inventory" "$playbook" >"$out/run2.log" 2>&1 || { tail -n 40 "$out/run2.log"; echo "FAIL: second run"; return 1; }
  assert_recap "$out/run2.log"
  # Drift: change a managed file by hand; check mode must now see it.
  printf 'MaxAuthTries 99\n' >>/etc/ssh/sshd_config.d/10-hardening.conf
  ansible-playbook -i "$inventory" "$playbook" --check --diff >"$out/check.log" 2>&1 || true
  assert_recap "$out/check.log" --expect-changes
}

case ${1:-} in
  run) run_gate "${2:?playbook}" "${3:?inventory}" ;;
  assert-recap) assert_recap "${2:?file}" "${3:-}" ;;
  *) echo "usage: $0 run <playbook> <inventory> | assert-recap <file> [--expect-changes]" >&2; exit 2 ;;
esac
