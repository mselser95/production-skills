#!/usr/bin/env bash
# install-hosts-a-selftest.sh -- part a of the install-hosts selftest (the ownership table of the core lists its cases).
# The engine and the ownership table (one owner per case, checked in every part) are lib/install-hosts-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SELFTEST_PART=a
# MUTATION CASES (before the engine runs, cheap: the ownership check alone, SELFTEST_OWNERSHIP_ONLY): one planted change per COPY of the
# engine's own ih_ownership; the key fixture (a table that has lost, doubled or invented a row) must go RED: the real engine refuses it
# (rc 1), the mutant accepts it (rc 0). A mutation whose anchor is not found exactly once, or that leaves the copy identical, FAILS loudly.
core="$HERE/lib/install-hosts-core.sh"; mtmp="$(mktemp -d "${TMPDIR:-/tmp}/ih-own-mut.XXXXXX")" || exit 1; mfail=0
mutant() { # name old new fixture-awk : real engine on the fixture rc!=0 AND the mutated engine on the same fixture rc==0
  local nm="$1" real=0 mut=0 d="$mtmp/$1" rc ro mo; mkdir -p "$d/real/scripts/tests/lib" "$d/mut/scripts/tests/lib"  # the engine sits at scripts/tests/lib so its HERE/../../.. is its own fixture root, never a shared temp dir
  if ! OLD="$2" NEW="$3" SRC="$core" OUT="$d/mut/scripts/tests/lib/install-hosts-core.sh" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
open(os.environ["OUT"],"w").write(s.replace(o,os.environ["NEW"]))' || cmp -s "$core" "$d/mut/scripts/tests/lib/install-hosts-core.sh"; then
    echo "FAIL [mutation $nm]: anchor not found exactly once (or the mutant is identical to the original)"; mfail=$((mfail+1)); return 0
  fi
  awk "$4" "$core" >"$d/real/scripts/tests/lib/install-hosts-core.sh"; awk "$4" "$d/mut/scripts/tests/lib/install-hosts-core.sh" >"$d/mut.fx" && mv "$d/mut.fx" "$d/mut/scripts/tests/lib/install-hosts-core.sh"
  # exact outcomes: the real engine refuses with rc 1 and its `FAIL ownership` line; the mutant accepts with rc 0 and `ownership: ok`
  # (a mutant that crashes or fails to run satisfies neither, so it is not RED)
  ro="$(SELFTEST_OWNERSHIP_ONLY=1 SELFTEST_PART='' SELFTEST_ONLY='' bash "$d/real/scripts/tests/lib/install-hosts-core.sh" 2>&1)"; rc=$?; [[ $rc -eq 1 && $ro == "FAIL ownership"* ]] && real=1
  mo="$(SELFTEST_OWNERSHIP_ONLY=1 SELFTEST_PART='' SELFTEST_ONLY='' bash "$d/mut/scripts/tests/lib/install-hosts-core.sh" 2>&1)"; rc=$?; [[ $rc -eq 0 && $mo == "ownership: ok" ]] && mut=1
  if [[ $real -eq 1 && $mut -eq 1 ]]; then echo "MUTATION-RED: $nm"; else echo "FAIL [mutation $nm not RED] (real refuses=$real, mutant accepts=$mut)"; mfail=$((mfail+1)); fi
}
# 1. the "owned by no part" verdict dropped -> a case no part runs would pass unseen
mutant unowned-case-passes '[ -z "$dup$miss$extra" ]; }' '[ -z "$dup$extra" ]; }' '!/^#own c_usage /'
# 2. the "owned twice" verdict dropped -> a case run by both parts would pass (a double cost)
mutant double-owner-passes '[ -z "$dup$miss$extra" ]; }' '[ -z "$miss$extra" ]; }' '{print} /^#own c_usage /{print}'
# 3. the "owned but run by no case" verdict dropped -> a row for a case that no longer exists would pass
mutant stray-row-passes '[ -z "$dup$miss$extra" ]; }' '[ -z "$dup$miss" ]; }' '{print} /^#own c_usage /{print "#own c_no_such_case a"}'
rm -rf "$mtmp"
[[ $mfail -eq 0 ]] || { echo "0 ok, $mfail failed, 0 skipped"; exit 1; }
. "$HERE/lib/install-hosts-core.sh"
