#!/usr/bin/env bash
# sqlite-parts.sh -- the body of scripts/tests/sqlite-{a,b,c}-selftest.sh: the db-sqlite selftest
# (prod-new/modules/db-sqlite/scripts/tests/sqlite-selftest-core.sh) cut into three parts so no single CI suite is the shard floor.
# The core keeps every case and runs ALL of them when SQLITE_SELFTEST_PART is unset (a generated repo's `make verify` runs it
# whole); under SQLITE_SELFTEST_PART=a|b|c it runs only the cases registered after its `part <x>` marker. The wrapper sets
# SQLITE_PART and sources this file. Final line: `<N> ok, <M> failed` (the core's, plus ONE case: the ownership check).
#
# THE OWNERSHIP CHECK (the one added case, run by each part): the core in count mode (SELFTEST_COUNT_ONLY=1, SQLITE_SELFTEST_OWNERS=1, nothing
# executes) lists `owner <case> <part>` for EVERY case. It must hold that
#   - the three wrapper files exist (a deleted wrapper takes its share of the cases out of CI; evidence-record's SUITE_PARTS row drops the core);
#   - every case is owned by one of a, b, c, and by one only (a case tagged for no wrapper, or listed twice, runs nowhere / twice);
#   - the three parts' `would run` counts add up to the whole's.
# TEST ONLY: SQLITE_SELFTEST_CORE names another copy of the core and SQLITE_WRAPPERS_DIR another wrapper directory (how the check was proven RED: a core whose
# `part b` markers read `part d`, and a directory without sqlite-b-selftest.sh).
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO=$(cd "$HERE/../../.." && pwd)
CORE=${SQLITE_SELFTEST_CORE:-$REPO/prod-new/modules/db-sqlite/scripts/tests/sqlite-selftest-core.sh}
WRAPPERS_DIR=${SQLITE_WRAPPERS_DIR:-$REPO/scripts/tests}
PARTS="a b c"
[ -f "$CORE" ] || { echo "sqlite parts: the core selftest is missing: $CORE" >&2; exit 2; }
case " $PARTS " in *" ${SQLITE_PART:-} "*) ;; *) echo "sqlite parts: SQLITE_PART='${SQLITE_PART:-}' is not one of: $PARTS" >&2; exit 2 ;; esac
T=$(mktemp -d "${TMPDIR:-/tmp}/sqlite-parts.XXXXXX"); trap 'rm -rf "$T"' EXIT

SQLITE_SELFTEST_PART=$SQLITE_PART bash "$CORE" >"$T/out" 2>&1; rc=$?
cat "$T/out"
last=$(grep -E '^[0-9]+ ok, [0-9]+ failed$' "$T/out" | tail -n 1)
if [ -z "$last" ]; then echo "FAIL part $SQLITE_PART: the core printed no 'N ok, M failed' line (rc=$rc)"; echo "0 ok, 1 failed"; exit 1; fi
ok=${last%% ok,*}; failed=${last#*, }; failed=${failed%% failed}
[ "$rc" = 0 ] || [ "$failed" != 0 ] || { failed=1; echo "FAIL part $SQLITE_PART: the core exited $rc after reporting 0 failed"; }

why=""
for p in $PARTS; do [ -f "$WRAPPERS_DIR/sqlite-$p-selftest.sh" ] || why="$why wrapper sqlite-$p-selftest.sh is missing;"; done
SELFTEST_COUNT_ONLY=1 SQLITE_SELFTEST_OWNERS=1 bash "$CORE" >"$T/all" 2>&1
whole=$(sed -n 's/^would run: \([0-9][0-9]*\) ok$/\1/p' "$T/all")
[ -n "$whole" ] || why="$why the core's count mode printed no 'would run' line;"
sum=0
for p in $PARTS; do
  n=$(SELFTEST_COUNT_ONLY=1 SQLITE_SELFTEST_PART=$p bash "$CORE" 2>&1 | sed -n 's/^would run: \([0-9][0-9]*\) ok$/\1/p')
  [ -n "$n" ] || { why="$why part $p printed no 'would run' line;"; continue; }
  eval "n_$p=$n"; sum=$((sum + n))
done
[ -z "$whole" ] || [ "$sum" = "$whole" ] || why="$why parts a+b+c run $sum cases, the whole run $whole;"
grep '^owner ' "$T/all" | awk '{print $2}' | sort | uniq -d > "$T/dup"
[ ! -s "$T/dup" ] || why="$why a case is listed twice: $(head -n 3 "$T/dup" | tr '\n' ' ');"
orphans=$(grep '^owner ' "$T/all" | awk -v ok=" $PARTS " 'index(ok, " " $3 " ") == 0 {print $2 "=" $3}' | head -n 3 | tr '\n' ' ')
[ -z "$orphans" ] || why="$why a case is owned by no wrapper: $orphans;"
[ "$(grep -c '^owner ' "$T/all")" -gt 0 ] || why="$why the core listed no owner;"
if [ -z "$why" ]; then ok=$((ok+1)); echo "PASS parts-own-every-case-once: $whole cases = a ${n_a:-?} + b ${n_b:-?} + c ${n_c:-?}, each owned by exactly one wrapper"
else failed=$((failed+1)); echo "FAIL parts-own-every-case-once:$why"; fi
echo "$ok ok, $failed failed"
[ "$failed" = 0 ]
