#!/usr/bin/env bash
# mongo-parts.sh -- the body of scripts/tests/mongo-{a,b,c,d}-selftest.sh: the db-mongo selftest
# (prod-new/modules/db-mongo/scripts/tests/mongo-selftest-core.sh) cut into four parts so no single CI suite is over the per-suite ceiling.
# The core keeps every case and runs ALL of them when MONGO_SELFTEST_PART is unset (a generated repo's `make verify` runs it
# whole); under MONGO_SELFTEST_PART=a|b|c|d it runs only the cases registered after its `part <x>` marker. The wrapper sets
# MONGO_PART and sources this file. Final line: `mongo-selftest: <N> ok (mutations RED of <T>)` (the core's, plus ONE case: the ownership check).
#
# THE OWNERSHIP CHECK (the one added case, run by each part): the core in count mode (SELFTEST_COUNT_ONLY=1, MONGO_SELFTEST_OWNERS=1, nothing
# executes) lists `owner <case> <part>` for EVERY case. It must hold that
#   - the four wrapper files exist (a deleted wrapper takes its share of the cases out of CI);
#   - every case is owned by one of a, b, c, d (a case tagged for no wrapper runs nowhere), and listed once;
#   - the four parts' `would run` counts add up to the whole's, and the owner lines to the same number.
# TEST ONLY: MONGO_SELFTEST_CORE names another copy of the core and MONGO_WRAPPERS_DIR another wrapper directory (how the check was proven RED: a core whose
# `part b` marker reads `part d`, and a directory without mongo-b-selftest.sh).
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO=$(cd "$HERE/../../.." && pwd)
CORE=${MONGO_SELFTEST_CORE:-$REPO/prod-new/modules/db-mongo/scripts/tests/mongo-selftest-core.sh}
WRAPPERS_DIR=${MONGO_WRAPPERS_DIR:-$REPO/scripts/tests}
PARTS="a b c d"
[ -f "$CORE" ] || { echo "mongo parts: the core selftest is missing: $CORE" >&2; exit 2; }
case " $PARTS " in *" ${MONGO_PART:-} "*) ;; *) echo "mongo parts: MONGO_PART='${MONGO_PART:-}' is not one of: $PARTS" >&2; exit 2 ;; esac
T=$(mktemp -d "${TMPDIR:-/tmp}/mongo-parts.XXXXXX"); trap 'rm -rf "$T"' EXIT

MONGO_SELFTEST_PART=$MONGO_PART bash "$CORE" >"$T/out" 2>&1; rc=$?
cat "$T/out"
last=$(grep -E '^mongo-selftest: [0-9]+ ok \(mutations RED of [0-9]+\)$' "$T/out" | tail -n 1)
if [ -z "$last" ]; then echo "FAIL part $MONGO_PART: the core printed no 'mongo-selftest: N ok (mutations RED of T)' line (rc=$rc)"; echo "mongo-selftest: 0 ok (mutations RED of 1)"; exit 1; fi
ok=${last#mongo-selftest: }; ok=${ok%% ok*}; total=${last##*RED of }; total=${total%)}
[ "$rc" = 0 ] || [ "$ok" != "$total" ] || { total=$((total+1)); echo "FAIL part $MONGO_PART: the core exited $rc after reporting every case ok"; }

why=""
for p in $PARTS; do [ -f "$WRAPPERS_DIR/mongo-$p-selftest.sh" ] || why="$why wrapper mongo-$p-selftest.sh is missing;"; done
MONGO_SELFTEST_OWNERS=1 SELFTEST_COUNT_ONLY=1 bash "$CORE" >"$T/all" 2>&1
whole=$(sed -n 's/^would run: \([0-9][0-9]*\) ok$/\1/p' "$T/all")
[ -n "$whole" ] || why="$why the core's count mode printed no 'would run' line;"
sum=0
for p in $PARTS; do
  n=$(SELFTEST_COUNT_ONLY=1 MONGO_SELFTEST_PART=$p bash "$CORE" 2>&1 | sed -n 's/^would run: \([0-9][0-9]*\) ok$/\1/p')
  [ -n "$n" ] || { why="$why part $p printed no 'would run' line;"; continue; }
  eval "n_$p=$n"; sum=$((sum + n))
done
[ -z "$whole" ] || [ "$sum" = "$whole" ] || why="$why parts a+b+c+d run $sum cases, the whole run $whole;"
owners=$(grep -c '^owner ' "$T/all")
[ -z "$whole" ] || [ "$owners" = "$whole" ] || why="$why the core listed $owners owners for $whole cases;"
grep '^owner ' "$T/all" | awk '{print $2}' | sort | uniq -d > "$T/dup"
[ ! -s "$T/dup" ] || why="$why a case is listed twice: $(head -n 3 "$T/dup" | tr '\n' ' ');"
orphans=$(grep '^owner ' "$T/all" | awk -v ok=" $PARTS " 'index(ok, " " $3 " ") == 0 {print $2 "=" $3}' | head -n 3 | tr '\n' ' ')
[ -z "$orphans" ] || why="$why a case is owned by no wrapper: $orphans;"
[ "$owners" -gt 0 ] || why="$why the core listed no owner;"
total=$((total+1))
if [ -z "$why" ]; then ok=$((ok+1)); echo "RED  parts-own-every-case-once: $whole cases = a ${n_a:-?} + b ${n_b:-?} + c ${n_c:-?} + d ${n_d:-?}, each owned by exactly one wrapper"
else echo "FAIL parts-own-every-case-once:$why"; fi
echo "mongo-selftest: $ok ok (mutations RED of $total)"
[ "$ok" = "$total" ]
