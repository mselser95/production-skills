#!/usr/bin/env bash
# assembled-unit-mongo-verify-selftest.sh -- make verify of db-mongo in an assembled monorepo under a docker shim (promtool calls on the pinned digest) and the tree-vs-assembled selftest counts.
# Thin driver over lib/assembled-unit.sh (module table, cases, mutations are documented there). Hermetic: no Docker, no network.
# derived-from: scripts/assemble.py (module.json at a module root is always excluded) -- candidate, pinning: false, ttl: 2027-06-30
# Final line: "<N> ok, <M> failed[, K skipped]". Exit: 0 ok - 1 a case failed - 2 no case ran.
# shellcheck disable=SC2154  # tmp is set by au_init (sourced library)
set -uo pipefail
# shellcheck source=lib/assembled-unit.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/assembled-unit.sh"
au_init
au_shim
au_run_parallel au_verify_body "$(au_vrow db-mongo)"

# MUTATION CASES: ONE key rule of the unit's `make verify` neutered in a copy of the assembled repo must be SEEN by the docker-call assertions of au_verify_body
# (promtool check AND test rules, every call on the digest of the lock). The anchor must hit exactly once, else the case FAILs. MUTATION-RED is printed in the caught branch.
mutation_verify() { # NAME MODULE UNIT LOCK MAKEFILE-OLD MAKEFILE-NEW "PROMTOOL-CALLS CHECK TEST ON-IMAGE" (the exact counts the weakened verify must show)
  local n=$1 m=$2 u=$3 lock=$4 old=$5 new=$6 want=$7 d="$tmp/mutv-$1" dig np c t e mrc
  rm -rf "$d"; cp -R "$tmp/v-$m" "$d" || { fail "mutation $n: no assembled copy"; return; }
  subst "$d/$u/Makefile" "$old" "$new" || { fail "mutation $n: anchor not found exactly once"; return; }
  : >"$d.log"; PATH="$tmp/shim:$PATH" DOCKER_SHIM_LOG="$d.log" SELFTEST_COUNT_ONLY=1 make -C "$d/$u" verify >"$d.out" 2>&1; mrc=$?
  dig=$(sed -n 's/^prometheus.digest = //p' "$d/$u/$lock")
  np=$(grep -c "promtool" "$d.log"); c=$(grep -c "check rules" "$d.log"); t=$(grep -c "test rules" "$d.log"); e=$(grep -c -F -- "@$dig" "$d.log")
  # caught = the weakened `make verify` RAN (rc 0) and the docker-call assertions see EXACTLY the counts that one change must produce; a crash gives other counts
  if [ -n "$dig" ] && [ "$mrc" -eq 0 ] && [ "$np $c $t $e" = "$want" ]; then pass "mutation $n: the mutant verify is seen by the docker-call assertions"; echo "MUTATION-RED: $n"
  else fail "mutation $n: the docker-call assertions did not see the mutant as expected" "rc=$mrc promtool=$np check=$c test=$t onimage=$e want=$want"; fi
}

mutation_verify test-rules-dropped db-mongo mongo observability/image.lock ' test rules /a/mongo.rules.test.yml' ' check rules /a/mongo.rules.test.yml' "2 2 0 2" >"$tmp/mut1" 2>&1; au_tally "$tmp/mut1"
# shellcheck disable=SC2016  # $(PROM) is the Makefile's own text, matched literally
mutation_verify image-unpinned db-mongo mongo observability/image.lock '$(PROM) check rules /a/mongo.rules.yml' 'alpine:3 check rules /a/mongo.rules.yml' "2 1 1 1" >"$tmp/mut2" 2>&1; au_tally "$tmp/mut2"
au_finish
