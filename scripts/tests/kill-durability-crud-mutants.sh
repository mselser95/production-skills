#!/usr/bin/env bash
# kill-durability-crud-mutants.sh -- the strict post-kill check of prod-new/template-crud's
# kill-durability-crud.sh must go RED on each way a row can be wrong, and stay green on a control.
#
# WHY. The script asserts after kill -9 that every acked write is present AND every present row is whole
# (id attempted, amount equals the client-sent "n.50", status draft|issued, version matches status, no
# phantom 'issued'). Only "acked create lost" had been shown RED; the whole-row and phantom checks were
# exercised on a green control only. Here a real crud tree is instantiated (select-example.sh crud, the
# placeholders substituted as select-example-selftest does) and the script is copied with ONE line
# inserted after the restart, before the verdict, which injects a corruption at the DB level
# ($KD_INJECT, shell). The service is not changed. Mutants: (1) wrong amount, (2) issued with version 0
# (half-applied move), (3) 'issued' row whose move was never attempted (phantom), (4) a row id never
# attempted, (5) an acked create deleted, (6) the in-flight evidence (a request whose connection the kill broke, curl 52/56) erased: the
# in-flight assertion is event-based, not attempts-minus-acks. Each must exit 1 and name its violation; the control must exit 0 and each run is timed.
#
# MANUAL docker lane, deliberately NOT a *-selftest.sh: the CI selftest image has no docker, so the suite lists
# (mutation-baseline, weights, suite-inputs) do not pick it up, like `make kill-durability` itself.
# Needs docker, go, curl. Exit 2 if any is missing; pulls the script's pinned postgres image when absent.
# provenance: candidate
# ttl: 2027-01-20
# Usage: bash scripts/tests/kill-durability-crud-mutants.sh
# Exit:  0 all cases behaved; 1 a case failed; 2 cannot run.
set -uo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/kd-crud-selftest.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
for t in go docker curl python3; do command -v "$t" >/dev/null || { echo "kill-durability-crud: $t is required"; exit 2; }; done
docker info >/dev/null 2>&1 || { echo "kill-durability-crud: docker daemon not reachable"; exit 2; }
export GOCACHE="${GOCACHE:-$tmp/gocache}" CGO_ENABLED=0
# The image is the script's own pinned default; the selftest (not the script) pulls it when absent.
if [ -z "${E2E_PG_IMAGE:-}" ]; then
  E2E_PG_IMAGE="$(sed -n 's/.*E2E_PG_IMAGE:-\([^}]*\)}".*/\1/p' "$repo/prod-new/template-crud/scripts/kill-durability-crud.sh" | head -n 1)"
fi
export E2E_PG_IMAGE
[ -n "$E2E_PG_IMAGE" ] || { echo "kill-durability-crud: cannot read the pinned image"; exit 2; }
docker image inspect "$E2E_PG_IMAGE" >/dev/null 2>&1 || docker pull -q "$E2E_PG_IMAGE" >/dev/null 2>&1 \
  || { echo "kill-durability-crud: image $E2E_PG_IMAGE missing and not pullable"; exit 2; }

CASES=0; FAILED=0
ok()   { CASES=$((CASES+1)); printf '  ok   %s\n' "$1"; }
fail() { CASES=$((CASES+1)); FAILED=$((FAILED+1)); printf '  FAIL %s\n' "$1"; }

d="$tmp/crud"
bash "$repo/prod-new/scripts/select-example.sh" crud "$d" >/dev/null 2>&1 || { echo "kill-durability-crud: select-example.sh crud failed"; exit 2; }
( cd "$d" || exit 1
  grep -rlI -e '<OWNER>' -e '<SERVICE>' . | while IFS= read -r f; do
    sed -e 's#<OWNER>#acme#g' -e 's#<SERVICE>#svc#g' "$f" >"$f.sub" && mv "$f.sub" "$f" || exit 1
  done
  [ -d 'cmd/<SERVICE>' ] && mv 'cmd/<SERVICE>' cmd/svc
  exit 0 ) || { echo "kill-durability-crud: substitution failed"; exit 2; }

# Insert the hook right before the single dump line (a missing anchor is an error, not a pass).
src="$d/scripts/kill-durability-crud.sh"
anchor='^psql_q -c "SELECT id||'
[ "$(grep -c "$anchor" "$src")" = 1 ] || { echo "kill-durability-crud: anchor line not found exactly once"; exit 2; }
sed "/$anchor/i\\
[ -z \"\${KD_INJECT:-}\" ] || eval \"\$KD_INJECT\"" "$src" >"$d/scripts/kd-mutant.sh" || exit 2

# run <name> <expected rc> <expected stderr fragment|-> <inject shell|''>
run() {
  local name=$1 want=$2 frag=$3 inj=$4 t0 t1 out rc
  t0=$(date +%s)
  out=$(cd "$d" && KD_INJECT="$inj" KD_INJECT_PRE="${PRE:-}" bash scripts/kd-mutant.sh 2>&1); rc=$?
  t1=$(date +%s)
  if [ "$rc" != "$want" ]; then fail "$name: rc=$rc want $want: $(printf '%s' "$out" | tail -n 3 | tr '\n' '|' | cut -c1-240)"; return; fi
  case "$out" in *"$frag"*) ;; *) fail "$name: output does not name '$frag'"; return ;; esac
  ok "$name: rc=$rc ($((t1-t0))s total incl. build+postgres)"
}

first='(SELECT id FROM invoices ORDER BY id LIMIT 1)'
run "control (no injection) is green" 0 "all whole" ""
run "mutant 1: wrong amount" 1 "is not the client-sent" \
  "psql_q -c \"UPDATE invoices SET amount='999.99' WHERE id=$first\" >/dev/null"
run "mutant 2: issued with version 0 (half-applied move)" 1 "half-applied move" \
  "psql_q -c \"UPDATE invoices SET status='issued', version=0 WHERE id=$first\" >/dev/null"
run "mutant 3: phantom issued row, move never attempted" 1 "issued but no move was ever attempted" \
  "echo 'create kd-9-1' >>\"\$WORK/attempts.txt\"; psql_q -c \"INSERT INTO invoices VALUES ('kd-9-1','1.50','issued',1)\" >/dev/null"
run "mutant 4: row id never attempted" 1 "phantom or malformed row" \
  "psql_q -c \"INSERT INTO invoices VALUES ('kd-9-77','77.50','draft',0)\" >/dev/null"

run "mutant 5: an acknowledged create is lost" 1 "strict durability violation" \
  "psql_q -c \"DELETE FROM invoices WHERE id=$first\" >/dev/null"
# the in-flight check: erase the evidence that a connection was open at the kill (as if the kill landed between requests)
PRE="sed -i.bak -E '/ curl=(52|56)\$/d' \"\$WORK/results.txt\""
run "mutant 6: no request in flight at the kill" 1 "no request was in flight" ""
PRE=""

echo "kill-durability-crud-mutants: $CASES cases, $FAILED failed"
[ "$FAILED" = 0 ]
