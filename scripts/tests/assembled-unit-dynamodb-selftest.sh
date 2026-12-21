#!/usr/bin/env bash
# assembled-unit-dynamodb-selftest.sh -- check-fast of db-dynamodb in an assembled repo (monorepo, single) with its repo.yaml and module-tree cases.
# Thin driver over lib/assembled-unit.sh (module table, cases, mutations are documented there). Hermetic: no Docker, no network.
# derived-from: scripts/assemble.py (module.json at a module root is always excluded) -- candidate, pinning: false, ttl: 2027-06-30
# Final line: "<N> ok, <M> failed[, K skipped]". Exit: 0 ok - 1 a case failed - 2 no case ran.
# shellcheck disable=SC2154  # tmp is set by au_init (sourced library)
set -uo pipefail
# shellcheck source=lib/assembled-unit.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/assembled-unit.sh"
au_init
au_lib_selftest >"$tmp/lib" 2>&1; au_tally "$tmp/lib"   # the lib's recogniser of "the selftest passes --manifest": real file accepted, evasions refused
au_run_parallel au_check_body "$(au_row db-dynamodb)"

# MUTATION CASES: the gate with ONE key rule neutered must PASS a unit that breaks that rule, while the real gate refuses it (so the fixture, not a
# coincidence, carries the case). The anchor must hit exactly once and the fixture edit must apply, else the case FAILs. MUTATION-RED is printed in the caught branch.
mutation_gate() { # NAME MODULE UNIT CHECK GREEN-RE GATE-OLD GATE-NEW FIXTURE-FILE FIX-OLD FIX-NEW RULE
  local n=$1 m=$2 u=$3 chk=$4 gl=$5 old=$6 new=$7 ff=$8 fo=$9 fn=${10} rule=${11} d="$tmp/mut-$1" rc
  rm -rf "$d"; mkdir -p "$d"
  python3 -I -B "$here/scripts/assemble.py" --modules-dir "$mods_dir" --dest "$d/real" --layout single --module "$m" >"$d/asm.log" 2>&1 || { fail "mutation $n: assemble"; return; }
  FO="$fo" FN="$fn" python3 -I - "$d/real/$u/$ff" <<'PY' || { fail "mutation $n: fixture anchor not found"; return; }
import os, sys
p = sys.argv[1]; s = open(p).read(); o = os.environ["FO"]
if o not in s: sys.exit(1)
open(p, "w").write(s.replace(o, os.environ["FN"]))
PY
  cp -R "$d/real" "$d/mut"
  subst "$d/mut/scripts/$chk" "$old" "$new" || { fail "mutation $n: gate anchor not found exactly once"; return; }
  bash "$d/real/scripts/$chk" --root "$d/real" >"$d/real.out" 2>&1; rc=$?
  if [ "$rc" -eq 0 ] || ! grep -Eq -- "FAIL $rule" "$d/real.out"; then fail "mutation $n: the real gate refuses the broken unit" "rc=$rc"; return; fi
  bash "$d/mut/scripts/$chk" --root "$d/mut" >"$d/mut.out" 2>&1; rc=$?
  if [ "$rc" -eq 0 ] && grep -Eq -- "$gl" "$d/mut.out"; then pass "mutation $n: the gate without the rule passes the unit the real gate refuses"; echo "MUTATION-RED: $n"
  else fail "mutation $n: the mutant gate still refuses the broken unit" "rc=$rc $(tail -n 1 "$d/mut.out")"; fi
}

mutation_gate read-only-unchecked db-dynamodb dynamodb dynamodb-check.sh '^FAIL 0$' '(r"^\s*read_only:\s*true\s*$", "read_only: true"), ' '' compose.yml 'read_only: true' 'read_only: false' COMPOSE >"$tmp/mut1" 2>&1; au_tally "$tmp/mut1"
mutation_gate in-memory-unchecked db-dynamodb dynamodb dynamodb-check.sh '^FAIL 0$' ', (r"\"-inMemory\"", "-inMemory (the test bed keeps no state)")):' '):' compose.yml '"-inMemory", ' '' COMPOSE >"$tmp/mut2" 2>&1; au_tally "$tmp/mut2"
au_finish
