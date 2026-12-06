#!/usr/bin/env bash
# ledger-pin-check: a ledger's `# max-rows: N` pin never rises against a BASE ref.
#   scripts/ledger-pin-check.sh [--base <ref>]      (default origin/master)
# Ledgers = tracked files with the header in their first 10 lines (found from the tree, no list).
# A pin is exactly (0|[1-9][0-9]{0,5}); a malformed or repeated pin FAILS. Raises are impossible by
# design (no escape file): fix the finding or shrink another row. A ledger that had a pin at base
# must still be a regular tracked file with a pin <= base's: removed, moved or symlinked FAILS.
# A moved ledger shows as "gone" (its old path) and fails; a new ledger otherwise passes.
# CI (shallow checkout) must first run:
#   git fetch --no-tags --depth=1 origin +master:refs/remotes/origin/master
set -u
die() { echo "ledger-pin-check: $*" >&2; exit 2; }
base=origin/master
while [ $# -gt 0 ]; do
  case $1 in
    --base) [ $# -ge 2 ] || die "--base needs a ref"; base=$2; shift 2 ;;
    *) die "usage: $0 [--base <ref>]" ;;
  esac
done
case $base in -*) die "refusing ref '$base': leading '-'" ;; esac
case $base in *[!A-Za-z0-9._/@-]*|'') die "refusing ref '$base': only [A-Za-z0-9._/@-] allowed" ;; esac
cd "$(git rev-parse --show-toplevel)" || die "not in a git repo"
if ! sha=$(git rev-parse --verify --quiet --end-of-options "$base^{commit}"); then
  if [ "$base" = origin/master ]; then hint="run: git fetch --no-tags --depth=1 origin +master:refs/remotes/origin/master"
  else hint="fetch $base first"; fi
  git remote | grep -qx origin || hint="$hint (this repo has no 'origin' remote)"
  [ "$(git rev-parse --is-shallow-repository 2>/dev/null)" = true ] && hint="$hint (shallow checkout)"
  echo "FAIL: base ref '$base' cannot be resolved; $hint" >&2; exit 1
fi
# pin_of: prints a pin, "" (no header line) or BAD (malformed or more than one header line)
pin_of() { awk 'NR>10{exit} /^# max-rows:/{n++; if ($0 ~ /^# max-rows: (0|[1-9][0-9]?[0-9]?[0-9]?[0-9]?[0-9]?)$/) p=$3; else bad=1}
  END{ if (n>1||bad) print "BAD"; else if (n==1) print p }'; }
fail=0; ok=0
bad() { echo "FAIL: $*" >&2; fail=1; }
basepins=""
while IFS= read -r -d '' e; do
  f=${e#"$sha:"}; old=$(git show "$sha:$f" | pin_of)
  [ -n "$old" ] || continue
  [ "$old" != BAD ] || { bad "$f: malformed pin at $base"; continue; }
  if [ ! -f "$f" ] || [ -L "$f" ] || ! git ls-files --error-unmatch -- "$f" >/dev/null 2>&1; then
    bad "ledger $f had pin $old at $base: it may shrink to 0 rows but not be removed or moved"; continue
  fi
  new=$(pin_of < "$f")
  case $new in
    '') bad "$f: max-rows pin removed (had $old at $base)" ;;
    BAD) bad "$f: malformed or repeated max-rows pin (want 0 or 1-6 digits, no sign/leading zero)" ;;
    *) if [ "$new" -gt "$old" ]; then bad "$f: max-rows rose $old -> $new vs $base: fix the finding or shrink another row; a pin never rises"
       else ok=$((ok+1)); fi ;;
  esac
  basepins="$basepins|$f|"
done < <(git grep -I -l -z -E '^# max-rows:' "$sha" -- . 2>/dev/null)
while IFS= read -r -d '' f; do
  case $basepins in *"|$f|"*) continue ;; esac
  [ -f "$f" ] && [ ! -L "$f" ] || continue
  new=$(pin_of < "$f"); [ -n "$new" ] || continue
  [ "$new" != BAD ] || { bad "$f: malformed or repeated max-rows pin"; continue; }
  echo "$f: new ledger, pin $new"; ok=$((ok+1))
done < <(git grep -I -l -z -E '^# max-rows:' -- . 2>/dev/null)
[ "$fail" = 0 ] || exit 1
echo "$ok ledger(s) ok"
