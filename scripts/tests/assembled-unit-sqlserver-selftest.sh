#!/usr/bin/env bash
# assembled-unit-sqlserver-selftest.sh -- check-fast of db-sqlserver in an assembled repo (monorepo, single) with its repo.yaml and module-tree cases.
# Thin driver over lib/assembled-unit.sh (module table, cases, mutations are documented there). Hermetic: no Docker, no network.
# derived-from: scripts/assemble.py (module.json at a module root is always excluded) -- candidate, pinning: false, ttl: 2027-06-30
# Final line: "<N> ok, <M> failed[, K skipped]". Exit: 0 ok - 1 a case failed - 2 no case ran.
# shellcheck disable=SC2154  # tmp is set by au_init (sourced library)
set -uo pipefail
# shellcheck source=lib/assembled-unit.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/assembled-unit.sh"
au_init
au_lib_selftest >"$tmp/lib" 2>&1; au_tally "$tmp/lib"   # the lib's recogniser of "the selftest passes --manifest": real file accepted, evasions refused
au_run_parallel au_check_body "$(au_row db-sqlserver)"
# MUTATION CASES: one planted change per COPY of the gate; the key fixture must go RED (the real gate refuses it, the mutant accepts it).
# A mutation whose anchor is not found exactly once, or that leaves the copy identical, FAILS loudly (no MUTATION-RED line is printed for it).
mutant() { # name src out old new -> 0 when out is src with ONE occurrence of old replaced by new (and different from src); else a FAIL line
  if ! OLD="$4" NEW="$5" SRC="$2" OUT="$3" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$2" "$3"; then
    echo "FAIL mutation $1: anchor not found exactly once (or the mutant is identical to the original)"; return 1
  fi
}
mut_report() { # name real_red mut_green : the line is printed INSIDE the caught branch, from the two flags
  if [ "$2" = 1 ] && [ "$3" = 1 ]; then echo "MUTATION-RED: $1"; echo "ok   mutation $1: the real gate refuses the fixture, the mutant accepts it"
  else echo "FAIL mutation $1 not RED (real refuses=$2, mutant accepts=$3)"; fi
}
mut_chk() { # name fixture-fn old new rule : mutate the module's check, run it on a module copy broken by the fixture fn, want RULE named by the real check only
  local c="$tmp/mm-$1" rr=0 mg=0 mrc=0 rrc=0 o="$tmp/mm-$1.o"
  rm -rf "$c"; cp -R "$mods_dir/db-sqlserver" "$c"
  "$2" "$c" || { echo "FAIL mutation $1: the fixture edit changed nothing"; return; }
  bash "$c/scripts/sqlserver-check.sh" --root "$c" --manifest >"$o.r" 2>&1; rrc=$?; [ "$rrc" -ne 0 ] && grep -q -- "$5" "$o.r" && rr=1
  mutant "$1" "$mods_dir/db-sqlserver/scripts/sqlserver-check.sh" "$c/scripts/sqlserver-check.sh" "$3" "$4" || return 0
  bash "$c/scripts/sqlserver-check.sh" --root "$c" --manifest >"$o" 2>&1; mrc=$?
  # a catch needs a mutant that RAN: the gate's own count line printed, the rule's text gone, and every OTHER finding exactly as in the real run
  # (a crash or syntax error changes the output and the rc, so it is not a catch). rc: 0 when nothing else is left, else 1.
  grep -v -- "$5" "$o.r" | grep -Ev '^(FAIL [0-9]+)?$' >"$o.e"; grep -Ev '^(FAIL [0-9]+)?$' "$o" >"$o.g"
  local wrc=0; [ -s "$o.e" ] && wrc=1
  [ "$mrc" -eq "$wrc" ] && grep -qxE 'FAIL [0-9]+' "$o" && ! grep -q -- "$5" "$o" && cmp -s "$o.e" "$o.g" && mg=1
  mut_report "$1" "$rr" "$mg"
}
mut_lib() { # name anchor new bodyfn : the SAME lib with one helper mutated; BODY runs in a subshell sourcing it and prints "refused" or "accepted"
  local m="$tmp/mutlib-$1.sh" rr=0 mg=0
  mutant "$1" "$here/scripts/tests/lib/assembled-unit.sh" "$m" "$2" "$3" || return 0
  [ "$(. "$here/scripts/tests/lib/assembled-unit.sh"; "$4")" = refused ] && rr=1
  # shellcheck disable=SC1090  # the mutated lib copy is the point
  [ "$(. "$m"; "$4")" = accepted ] && mg=1
  mut_report "$1" "$rr" "$mg"
}
fx_bad_manifest() { sed -i.bak 's/"id": "db-sqlserver"/"id": "db-zzz"/' "$1/module.json"; ! cmp -s "$1/module.json" "$1/module.json.bak"; }
fx_stale() { sed -i.bak 's/^verified_utc = .*/verified_utc = 2020-01-01/' "$1/sqlserver/image.lock"; ! cmp -s "$1/sqlserver/image.lock" "$1/sqlserver/image.lock.bak"; }
# fixture bodies, run in a subshell with the helper under test sourced
fx_red_rc0() { printf 'boom\n' >"$tmp/fx.log"; if grep -q '^ok ' <<<"$(red x "$tmp/fx.log" 0 'NOPE' 'boom')"; then echo accepted; else echo refused; fi; }
fx_flag_absent() { if au_flag_passed 'CHECK=x; "$CHECK" "$root"'; then echo accepted; else echo refused; fi; }
{
  mut_chk module-json-contract fx_bad_manifest '!= EXPECT: fail("MODULE-JSON"' '!= EXPECT and False: fail("MODULE-JSON"' 'MODULE-JSON'
  mut_chk image-lock-stale fx_stale '.days > 365: fail("STALE", "image.lock verified_utc' '.days > 36500: fail("STALE", "image.lock verified_utc' 'STALE'
  mut_lib red-ignores-rc '[ "$3" -ne 0 ] && grep -Eq -- "$5"' 'true && grep -Eq -- "$5"' fx_red_rc0
  mut_lib flag-recogniser-open 'au_flag_passed() {' 'au_flag_passed() { return 0; }
au_flag_passed_orig() {' fx_flag_absent
} >"$tmp/mut" 2>&1; au_tally "$tmp/mut"
au_finish
