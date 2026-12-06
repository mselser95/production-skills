#!/usr/bin/env bash
# Hermetic selftest of scripts/ledger-pin-check.sh: one private git repo reset between scenarios, no network.
set -u
SRC=$(cd "$(dirname "$0")/.." && pwd)/ledger-pin-check.sh
T=$(mktemp -d "${TMPDIR:-/tmp}/lpc.XXXXXX"); trap 'rm -rf "$T"' EXIT
export HOME=$T/home TMPDIR=$T/tmp GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME" "$TMPDIR" "$T/r"
pass=0; failn=0
g() { git -c user.name=t -c user.email=t@t -c commit.gpgsign=false -c init.defaultBranch=master "$@"; }
ledger() { { echo "# max-rows: $2"; i=0; while [ $i -lt "$2" ]; do echo "r$i	x"; i=$((i+1)); done; } > "$1"; }
cd "$T/r" || exit 1; g init -q . ; mkdir d; ledger a.tsv 5; ledger d/b.tsv 3; echo plain > p.txt
g add -A; g commit -qm base; g branch base; g checkout -qb work
scen() { g reset -q --hard base; g clean -fdq; }
commit() { g add -A; }  # the script reads the tree + index, so staging is enough
run() { OUT=$(bash "${S:-$SRC}" "$@" 2>&1); RC=$?; }
want() { if [ "$RC" = "$2" ] && { [ -z "${3:-}" ] || printf '%s' "$OUT" | grep -qF -- "$3"; }; then pass=$((pass+1)); else
  failn=$((failn+1)); echo "FAIL $1: rc=$RC (want $2) out=$OUT" | head -c 300; echo; fi; }
s1() { scen; run --base base; want same-ok 0 "2 ledger(s) ok"; }
s2() { scen; ledger a.tsv 4; commit; run --base base; want fell-ok 0; }
s3() { scen; ledger a.tsv 6; commit; run --base base; want rose 1 "a pin never rises"; }
s4() { scen; ledger n.tsv 99; commit; run --base base; want new-ok 0 "n.tsv: new ledger, pin 99"; }
s5() { scen; sed 1d a.tsv > a2; mv a2 a.tsv; commit; run --base base; want pin-removed 1 "pin removed"; }
s6() { scen; run --base nonexist; want missing-base 1 "cannot be resolved"; }
s7() { scen; for r in "-x" "a b" ""; do run --base "$r"; want "hostile[$r]" 2 "refusing"; done; }
s8() { scen; ledger a.tsv 6; mkdir benchmarks; printf 'a.tsv\t5\t6\tm\tr\t2099-01-01\n' > benchmarks/ledger-pin-raises.tsv; commit
  run --base base; want no-escape 1 "rose 5 -> 6"; }
huge() { scen; sed '1s/.*/# max-rows: '"$1"'/' a.tsv > a2; mv a2 a.tsv; commit; run --base base; want "malformed[$1]" 1 "malformed"; }
s9() { huge 9223372036854775808; huge 014; huge +14; }
s10() { scen; { echo "# max-rows: 1"; cat a.tsv; } > a2; mv a2 a.tsv; commit; run --base base; want two-pins 1 "malformed or repeated"; }
s11() { scen; g mv a.tsv z.tsv; sed '1s/5/9/' z.tsv > z2; mv z2 z.tsv; commit; run --base base; want moved 1 "not be removed or moved"; }
s12() { scen; g rm -q a.tsv; commit; run --base base; want deleted 1 "not be removed or moved"; }
s13() { scen; g rm -q a.tsv; ln -s d/b.tsv a.tsv; commit; run --base base; want symlinked 1 "not be removed or moved"; }
s14() { scen; g rm -q a.tsv; ledger n.tsv 1; commit; run --base base; want moved-new 1 "not be removed or moved"; }
s15() { scen; ledger a.tsv 0; commit; run --base base; want shrink-to-zero 0; }
ALL="s1 s2 s3 s4 s5 s6 s7 s8 s9 s10 s11 s12 s13 s14 s15"
for f in $ALL; do $f; done
# shallow checkout: depth-1 clone of a feature branch has no origin/master; the printed fetch fixes it
scen; g checkout -qb feat; ledger a.tsv 6; g add -A; g commit -qm w; g branch -f master base; g checkout -q work
g clone -q --depth 1 --branch feat --single-branch "file://$T/r" "$T/sh" >/dev/null 2>&1; cd "$T/sh" || exit 1
run; want shallow-hint 1 "git fetch --no-tags --depth=1 origin +master:refs/remotes/origin/master"
fc=$(printf '%s' "$OUT" | sed -n 's/.*run: \(git fetch[^(]*\).*/\1/p'); g ${fc#git } >/dev/null 2>&1; run; want shallow-fetched 1 "a pin never rises"
[ "$(git rev-parse --is-shallow-repository)" = true ] && pass=$((pass+1)) || { failn=$((failn+1)); echo "FAIL not shallow"; }
run --base other/br; want other-base-hint 1 "fetch other/br first"
mkdir "$T/noorigin"; cd "$T/noorigin" && g init -q . && run; want no-origin 1 "no 'origin' remote"
cd "$T/r" || exit 1; g checkout -q work
mut() { # name sed-expr scenarios...
  nm=$1; M=$T/mut-$nm.sh; sed "$2" "$SRC" > "$M"; shift 2
  if cmp -s "$M" "$SRC"; then failn=$((failn+1)); echo "FAIL mutant $nm not applied"; return; fi
  b=$failn; p0=$pass; S=$M; for f in "$@"; do $f; done >/dev/null; S=$SRC; a=$failn; pass=$p0
  if [ "$a" -gt "$b" ]; then failn=$b; pass=$((pass+1)); else echo "FAIL mutant $nm survived"; fi
}
mut rise 's/\[ "\$new" -gt "\$old" \]/[ "$new" -gt 999999 ]/' s3
mut fell 's/\[ "\$new" -gt "\$old" \]/[ "$new" -ne "$old" ]/' s2
mut newledger 's/^  echo "\$f: new ledger, pin \$new"; ok=/  bad new; ok=/' s4
mut removed "s/'') bad \"\$f: max-rows pin removed[^;]*;;/'') : ;;/" s5
mut missingbase 's/echo "FAIL: base ref .\$base. cannot be resolved; \$hint" >&2; exit 1/echo "$hint"; exit 0/' s6
mut dash 's/^case \$base in -\*).*$//' s7
mut charset 's/^case \$base in \*\[!A-Za-z.*$//' s7
mut malformed 's/\[1-9\]\[0-9\]?\[0-9\]?\[0-9\]?\[0-9\]?\[0-9\]?/[0-9]+/' s9
mut multi 's/if (n>1||bad)/if (bad)/' s10
mut moved 's/bad "ledger \$f had pin/: "ledger $f had pin/' s11 s12
mut symlink 's/ || \[ -L "\$f" \]//' s13
echo "$pass ok"; [ "$failn" = 0 ]
