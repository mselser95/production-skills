#!/usr/bin/env bash
# assembled-unit-clickhouse-verify-selftest.sh -- make verify of db-clickhouse in an assembled monorepo under a docker shim (promtool calls on the pinned digest) and the tree-vs-assembled selftest counts. Its CPU is the module selftest, run twice (tree, assembled).
# Thin driver over lib/assembled-unit.sh (module table, cases, mutations are documented there). Hermetic: no Docker, no network.
# derived-from: scripts/assemble.py (module.json at a module root is always excluded) -- candidate, pinning: false, ttl: 2027-06-30
# Final line: "<N> ok, <M> failed[, K skipped]". Exit: 0 ok - 1 a case failed - 2 no case ran.
# shellcheck disable=SC2154  # tmp is set by au_init (sourced library)
set -uo pipefail
# shellcheck source=lib/assembled-unit.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/assembled-unit.sh"
au_init
au_shim
au_run_parallel au_verify_body "$(au_vrow db-clickhouse)"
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
mut_lib() { # name anchor new bodyfn : the SAME lib with one helper mutated; BODY runs in a subshell sourcing it and prints "refused" or "accepted"
  local m="$tmp/mutlib-$1.sh" rr=0 mg=0
  mutant "$1" "$here/scripts/tests/lib/assembled-unit.sh" "$m" "$2" "$3" || return 0
  [ "$(. "$here/scripts/tests/lib/assembled-unit.sh"; "$4")" = refused ] && rr=1
  # shellcheck disable=SC1090  # the mutated lib copy is the point
  [ "$(. "$m"; "$4")" = accepted ] && mg=1
  mut_report "$1" "$rr" "$mg"
}
# fixture bodies, run in a subshell with the helper under test sourced: "refused" = the gate sees the defect
fx_drift() { rm -rf "$tmp/fi-a" "$tmp/fi-b"; mkdir -p "$tmp/fi-a/d" "$tmp/fi-b/d"; echo 1 >"$tmp/fi-a/d/x"; echo 2 >"$tmp/fi-b/d/x"
  if [ -n "$(au_identical "$tmp/fi-a" "$tmp/fi-b")" ]; then echo refused; else echo accepted; fi; }
fx_guard_fewer() { printf 'manifest cases: run\nwould run: 5 ok\n' >"$tmp/fg-t"; printf 'manifest cases: skipped (no module.json: assembled repository)\n9 ok\n' >"$tmp/fg-a"
  if guard "$tmp/fg-t" "$tmp/fg-a" 1; then echo accepted; else echo refused; fi; }
fx_promtool_or() { if printf '%s\n' "sh -c promtool check rules a.yml || promtool test rules t.yml" | grep -Eq "$AU_PROMTOOL_BOTH"; then echo accepted; else echo refused; fi; }
{
  mut_lib identical-blind-to-bytes 'cmp -s "$1/$f" "$2/$f" ||' 'true ||' fx_drift
  mut_lib guard-count-not-compared '[ "$t" -gt "$(count "$2")" ]' '[ "$t" -ge 0 ]' fx_guard_fewer
  mut_lib promtool-sequence-open 'check rules[^;|&]*&&[^;|&]*promtool test rules' 'check rules.*promtool test rules' fx_promtool_or
} >"$tmp/mut" 2>&1; au_tally "$tmp/mut"
au_finish
