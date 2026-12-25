#!/usr/bin/env bash
# mongo-c-selftest.sh -- part c of the db-mongo selftest; the core (every case) is prod-new/modules/db-mongo/scripts/tests/mongo-selftest-core.sh,
# the shared body and the ownership check are lib/mongo-parts.sh. Env and final line: `mongo-selftest: <N> ok (mutations RED of <T>)`, exit 0 / 1 / 2.
export MONGO_PART=c
# shellcheck source=lib/mongo-parts.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/mongo-parts.sh"
# MUTATION CASES (appended after the part's own run, which leaves $T, $ok and $total in this shell): one planted change per COPY of the ownership
# check (lib/mongo-parts.sh), run against a stub core that lists two cases (owned by a and b; parts c and d own none); the key fixture must go RED (the real check refuses it, the mutated
# copy accepts it) and the stub's well-formed variant must be accepted by the real check (a green control). A mutation whose anchor is not found
# exactly once, or that leaves the copy identical, FAILS loudly (no MUTATION-RED line for it).
mp_rc=$?
mkdir -p "$T/mu/w" "$T/mu/none"; : > "$T/mu/w/mongo-a-selftest.sh"; : > "$T/mu/w/mongo-b-selftest.sh"; : > "$T/mu/w/mongo-c-selftest.sh"; : > "$T/mu/w/mongo-d-selftest.sh"
cat > "$T/mu/core.sh" <<'STUB'
#!/usr/bin/env bash
if [ -n "${SELFTEST_COUNT_ONLY:-}" ]; then
  if [ -n "${MONGO_SELFTEST_OWNERS:-}" ]; then
    echo "would run: 2 ok"
    case "${FAKE_MODE:-good}" in dup) echo "owner c1 a"; echo "owner c1 b" ;; orphan) echo "owner c1 a"; echo "owner c2 z" ;; *) echo "owner c1 a"; echo "owner c2 b" ;; esac
  else case "${MONGO_SELFTEST_PART:-}" in a|b) echo "would run: 1 ok" ;; *) echo "would run: 0 ok" ;; esac; fi
  exit 0
fi
echo "mongo-selftest: 1 ok (mutations RED of 1)"
STUB
mu_run() { # mu_run <parts script> <fake mode> <wrappers dir>: rc of the ownership check on the stub core
  ( MONGO_PART=a MONGO_SELFTEST_CORE="$T/mu/core.sh" MONGO_WRAPPERS_DIR="$3" FAKE_MODE="$2" bash "$1" >/dev/null 2>&1 ); }
mutant() { # mutant <name> <old> <new> <fake mode> <wrappers dir>
  local m="$T/mu/mut-$1.sh" real=0 mut=0
  if ! OLD="$2" NEW="$3" SRC="$HERE/mongo-parts.sh" OUT="$m" python3 -I -c '
import os,sys
s=open(os.environ["SRC"]).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
t=s.replace(o,os.environ["NEW"])
if t==s: sys.exit(3)
open(os.environ["OUT"],"w").write(t)'; then
    total=$((total+1)); echo "FAIL mutation $1: anchor not found exactly once (or the mutant is identical to the original)"; return 0
  fi
  total=$((total+1))
  if ! mu_run "$HERE/mongo-parts.sh" good "$T/mu/w"; then echo "FAIL mutation $1: the real check refuses the well-formed stub (no green control)"; return 0; fi
  mu_run "$HERE/mongo-parts.sh" "$4" "$5" || real=1
  mu_run "$m" "$4" "$5" && mut=1
  if [ $real -eq 1 ] && [ $mut -eq 1 ]; then ok=$((ok+1)); echo "MUTATION-RED: $1"; else echo "FAIL mutation $1 not RED (real refuses=$real, mutant accepts=$mut)"; fi
}
# 1. the listed-twice test dropped -> a case registered under two wrappers would run twice and go unnoticed
mutant dup-owner-dropped '[ ! -s "$T/dup" ] ||' 'true ||' dup "$T/mu/w"
# 2. the no-such-wrapper test dropped -> a case owned by a part no wrapper runs would pass
mutant orphan-owner-dropped '[ -z "$orphans" ] ||' 'true ||' orphan "$T/mu/w"
# 3. the wrapper-exists test dropped -> a deleted wrapper (its share of the cases out of CI) would pass
mutant missing-wrapper-dropped 'for p in $PARTS; do [ -f "$WRAPPERS_DIR/mongo-$p-selftest.sh" ] ||' 'for p in $PARTS; do true ||' good "$T/mu/none"
echo "mongo-selftest: $ok ok (mutations RED of $total)"
[ "$mp_rc" = 0 ] && [ "$ok" = "$total" ]
