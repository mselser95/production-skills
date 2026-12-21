#!/usr/bin/env bash
# shellcheck disable=SC2154  # the mutation cases at the end use the sourced engine's variables
# monorepo-root-ci-b-selftest.sh -- part b of the monorepo-root CI selftest: the pooled cases monorepo-root-ci-selftest.sh (part a) leaves to it
# (the even-numbered calls; see PARTS there). Same engine, same file; SELFTEST_PART=all there runs both.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SELFTEST_PART=b
. "$HERE/monorepo-root-ci-selftest.sh"
# MUTATION CASES (appended after the part's own run, which leaves the fixtures, $tmp, $modsrc, $ok and $bad in this shell): one planted change
# per COPY of the module; the key fixture must go RED (the real script refuses it, the mutated copy accepts it). A mutation whose anchor is not
# found exactly once, or that leaves the copy identical, FAILS loudly (no MUTATION-RED line for it).
mb_rc=$?
mutant() { # mutant <name> <file under the module> <old> <new> <fixture fn> <wanted pattern in the real run's stderr>
  local nm="$1" m="$tmp/mb-$1" r real=0 mut=0 o
  rm -rf "$m"; mkdir -p "$m"; cp -R "$modsrc/." "$m/"
  if ! OLD="$3" NEW="$4" F="$m/$2" "$py" -I -c '
import os,sys
f=os.environ["F"]; s=open(f).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
t=s.replace(o,os.environ["NEW"])
if t==s: sys.exit(3)
open(f,"w").write(t)'; then
    fail "mutation $nm" "anchor not found exactly once (or the mutant is identical to the original)"; return 0
  fi
  r="$($5)"
  o="$("$py" -I -B "$modsrc/$DISC" "$r" 2>&1 >/dev/null)"; [[ $? -ne 0 ]] && grep -Eq -- "$6" <<<"$o" && real=1
  "$py" -I -B "$m/$DISC" "$r" >/dev/null 2>&1 && mut=1
  if [[ $real -eq 1 && $mut -eq 1 ]]; then pass "mutation $nm: the real discovery refuses the fixture, the mutant accepts it"; echo "MUTATION-RED: $nm"
  else fail "mutation $nm not RED" "real refuses=$real, mutant accepts=$mut"; fi
}
fx_cache_path() { local r; r="$(mkinv mbcachepath "{ id: \"x\", kind: \"cache\", language: \"redis\", path: \"cache/redis\" }")"
  mkunit "$r" cache/redis $'.PHONY: check-fast verify\ncheck-fast verify:\n\t@echo ok'; echo "$r"; }
# 1. a Makefile that cannot be asked no longer stops discovery -> a broken unit Makefile would be skipped as if the target were absent
mutant undecidable-target-ignored scripts/monorepo-ci-matrix.py 'elif st in ("catch-all", "error"):' 'elif st in ("catch-all",):' fx_db_broken 'cannot be decided'
# 2. the fixed-path test dropped -> a registered language at the wrong path would be discovered
mutant fixed-path-dropped scripts/monorepo_check.py 'ok = (path == want) if top is None else' 'ok = True if top is None else' fx_cache_path 'must be redis'
rm -rf "$tmp"/mb-*
echo
echo "$ok ok, $bad failed${skipped:+, $skipped skipped}"
[[ $mb_rc -eq 0 && $bad -eq 0 ]]
