#!/usr/bin/env bash
# flake-ledger-selftest.sh -- proves scripts/flake-ledger.py finds a verdict flip on the SAME inputs and nothing else.
#
# Hermetic: synthetic run files in a scratch cache (the cache format the fetch step writes) and a scratch git repo for the
# git-inputs basis. Cases: pass->fail on one input digest is a flake; a different digest is a real change (NOT a flake);
# a failure with no green counterpart is not a flake; the same commit counts as the same inputs; git: an unrelated commit
# between a pass and a fail is the same inputs, a commit touching the suite's declared input cuts the chain, an unknown commit
# is not "same"; flips/runs/first/last/evidence ids are counted per (suite, case); the raw artifact parser reads results.tsv +
# cache-keys.tsv and skips a non-v3 line.
#
# Usage: flake-ledger-selftest.sh [--mutations]
#   --mutations  one `# MUT:<id>` line of the subject at a time on a scratch COPY; the suite must go RED. Exit 1 on any GREEN.
# Env:   FLAKE_LEDGER_SUBJECT  script under test (default ../flake-ledger.py)
# Output: "N ok, M failed" then "gate-count: N". Exit 0 all ok, 1 any failure.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail
case ${BASH_SOURCE[0]} in */*) here=$(cd "${BASH_SOURCE[0]%/*}" && pwd) ;; *) here=$(pwd) ;; esac
subject=${FLAKE_LEDGER_SUBJECT:-$here/../flake-ledger.py}
SELF="$here/${BASH_SOURCE[0]##*/}"
[ -r "$subject" ] || { echo "no subject at $subject" >&2; exit 2; }

# default run: prove ONE mutation (the loop below, restricted by MUT_ONLY); MUT_INNER stops the mutated run recursing
if [ -z "${MUT_INNER:-}" ] && [ "${1:-}" != --mutations ]; then MUT_INNER=1 MUT_ONLY=keyignored bash "$SELF" --mutations || { echo "FAIL: default-run mutation keyignored not caught"; exit 1; }; fi
if [ "${1:-}" = --mutations ]; then
  W=$(mktemp -d "${TMPDIR:-/tmp}/flakeledger-mut.XXXXXX"); trap 'rm -rf "$W"' EXIT
  green=0; red=0
  for m in nosamecommit keyignored gitalways passpassflip anyversion; do
    [ -n "${MUT_ONLY:-}" ] && [ "$m" != "$MUT_ONLY" ] && continue
    case $m in
      nosamecommit) sed '/MUT:nosamecommit/s/return "same-commit".*$/pass # mutated/' "$subject" >"$W/s.py" ;;
      keyignored) sed '/MUT:keyignored/s/return .*$/return "key" # mutated/' "$subject" >"$W/s.py" ;;
      gitalways) sed '/MUT:gitalways/s/return .*$/return "git-inputs" # mutated/' "$subject" >"$W/s.py" ;;
      passpassflip) sed '/MUT:passpassflip/s/if .*$/if False: # mutated/' "$subject" >"$W/s.py" ;;
      anyversion) sed '/MUT:anyversion/s/if .*$/if len(c) < 5: # mutated/' "$subject" >"$W/s.py" ;;
    esac
    cmp -s "$subject" "$W/s.py" && { echo "UNAPPLIED $m"; green=$((green + 1)); continue; }
    out=$(FLAKE_LEDGER_SUBJECT="$W/s.py" bash "$SELF" 2>&1); rc=$?
    if [ "$rc" -ne 0 ]; then red=$((red + 1)); echo "RED   $m: $(printf '%s\n' "$out" | grep -m1 '^FAIL')"
    echo "MUTATION-RED: $m"
    else green=$((green + 1)); echo "GREEN $m (the suite did not notice)"; fi
  done
  echo "mutations: $red red, $green green"; [ "$green" -eq 0 ]; exit
fi

T=$(mktemp -d "${TMPDIR:-/tmp}/flakeledger.XXXXXX"); trap 'rm -rf "$T"' EXIT
ok=0; bad=0
check() { # NAME CONDITION-RC
  if [ "$2" -eq 0 ]; then ok=$((ok + 1)); else bad=$((bad + 1)); echo "FAIL $1"; fi
}
[ -n "${MUT_INNER:-}" ] && check() { if [ "$2" -eq 0 ]; then ok=$((ok + 1)); else echo "FAIL $1"; exit 1; fi; } # default-run mutation: stop at the first case that kills it
run() { python3 -I -B "$subject" "$@"; }
# mkrun CACHE ID SHA CREATED [suite rc key evidence]...
mkrun() {
  local c=$1 id=$2 sha=$3 cr=$4; shift 4
  mkdir -p "$c/runs"
  { printf '#run\t%s\t%s\tsuccess\t%s\n' "$id" "$sha" "$cr"
    while [ $# -ge 4 ]; do printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4"; shift 4; done; } >"$c/runs/$id.tsv"
}
empty() { local r; r=$(rows "$1"); [ -z "$r" ]; }
rows() { grep -v '^#' "$1" | grep -v '^suite'; }
S=scripts/tests/a-selftest.sh

# 1. key basis: pass, fail, pass, fail on one digest = 3 flips over 4 runs
C=$T/c1; mkrun $C 1 aaa 2026-01-01T01 $S 0 k1 ok; mkrun $C 2 bbb 2026-01-01T02 $S 1 k1 "FAIL case-x boom"
mkrun $C 3 ccc 2026-01-01T03 $S 0 k1 ok; mkrun $C 4 ddd 2026-01-01T04 $S 1 k1 "FAIL case-x boom"
run build --cache $C --repo "$T/none" --out $T/o1.tsv >$T/o1.log 2>&1
check "key-flip-row" "$(rows $T/o1.tsv | awk -F'\t' '$1=="'$S'" && $2=="FAIL case-x boom" && $5==3 && $6==4 && $3=="2026-01-01T01" && $4=="2026-01-01T04" && $7=="key" {f=1} END{exit !f}'; echo $?)"
check "evidence-ids" "$(grep -q 'pass:1;fail:2;pass:3;fail:4' <<<"$(rows $T/o1.tsv)"; echo $?)"
check "summary-printed" "$(grep -q '^FLAKE '"$S"' \[FAIL case-x boom\]: 3 flip' $T/o1.log; echo $?)"

# 2. a different digest between the pass and the fail is a real change
C=$T/c2; mkrun $C 1 aaa 2026-01-01T01 $S 0 k1 ok; mkrun $C 2 bbb 2026-01-01T02 $S 1 k2 "FAIL x"
run build --cache $C --repo "$T/none" --out $T/o2.tsv >/dev/null 2>&1
check "changed-digest-not-flake" "$(empty $T/o2.tsv; echo $?)"
check "changed-digest-counted-as-cut" "$(grep -q '^# 1 verdict change(s) across a change of inputs' $T/o2.tsv; echo $?)"

# 3. a failure with no green counterpart is not a flake, and is counted as such
C=$T/c3; mkrun $C 1 aaa 2026-01-01T01 $S 1 k1 "FAIL x"; mkrun $C 2 bbb 2026-01-01T02 $S 1 k1 "FAIL x"
run build --cache $C --repo "$T/none" --out $T/o3.tsv >/dev/null 2>&1
check "lone-failure-not-flake" "$(empty $T/o3.tsv; echo $?)"
check "lone-failure-counted" "$(grep -q '1 suites failed with no green counterpart' $T/o3.tsv; echo $?)"

# 4. the same commit, no digests: same inputs; a different commit with no digests and no git is NOT the same
C=$T/c4; mkrun $C 1 aaa 2026-01-01T01 $S 0 - ok; mkrun $C 2 aaa 2026-01-01T02 $S 1 - "boom"
run build --cache $C --repo "$T/none" --out $T/o4.tsv >/dev/null 2>&1
check "same-commit-flake" "$(rows $T/o4.tsv | awk -F'\t' '$7=="same-commit" && $2=="-" {f=1} END{exit !f}'; echo $?)"
C=$T/c5; mkrun $C 1 aaa 2026-01-01T01 $S 0 - ok; mkrun $C 2 bbb 2026-01-01T02 $S 1 - "boom"
run build --cache $C --repo "$T/none" --out $T/o5.tsv >/dev/null 2>&1
check "no-evidence-no-flake" "$(empty $T/o5.tsv; echo $?)"

# 5. git basis
R=$T/repo; mkdir -p $R/dirx $R/diry; git -C $R init -q; git -C $R config user.email t@t; git -C $R config user.name t
printf 'a\n' >$R/dirx/f; printf 'a\n' >$R/diry/g; git -C $R add -A; git -C $R commit -qm c1; c1=$(git -C $R rev-parse HEAD)
printf 'b\n' >$R/diry/g; git -C $R commit -qam c2; c2=$(git -C $R rev-parse HEAD)
printf 'b\n' >$R/dirx/f; git -C $R commit -qam c3; c3=$(git -C $R rev-parse HEAD)
printf '# inputs\n%s\t%s\n' $S dirx >$T/inputs.tsv
C=$T/c6; mkrun $C 1 $c1 2026-01-01T01 $S 0 - ok; mkrun $C 2 $c2 2026-01-01T02 $S 1 - "FAIL g"
run build --cache $C --repo $R --inputs $T/inputs.tsv --out $T/o6.tsv >/dev/null 2>&1
check "git-unrelated-change-is-same-inputs" "$(rows $T/o6.tsv | awk -F'\t' '$7=="git-inputs" {f=1} END{exit !f}'; echo $?)"
C=$T/c7; mkrun $C 1 $c2 2026-01-01T01 $S 0 - ok; mkrun $C 2 $c3 2026-01-01T02 $S 1 - "FAIL g"
run build --cache $C --repo $R --inputs $T/inputs.tsv --out $T/o7.tsv >/dev/null 2>&1
check "git-input-change-cuts" "$(empty $T/o7.tsv; echo $?)"
C=$T/c8; mkrun $C 1 $c1 2026-01-01T01 $S 0 - ok; mkrun $C 2 0000000000000000000000000000000000000000 2026-01-01T02 $S 1 - "FAIL g"
run build --cache $C --repo $R --inputs $T/inputs.tsv --out $T/o8.tsv >/dev/null 2>&1
check "unknown-commit-not-same" "$(empty $T/o8.tsv; echo $?)"
# a suite with no inputs row is keyed on the whole tree: the diry change cuts it
C=$T/c9; mkrun $C 1 $c1 2026-01-01T01 other 0 - ok; mkrun $C 2 $c2 2026-01-01T02 other 1 - "FAIL g"
run build --cache $C --repo $R --inputs $T/inputs.tsv --out $T/o9.tsv >/dev/null 2>&1
check "no-inputs-row-is-whole-tree" "$(empty $T/o9.tsv; echo $?)"

# 6. a pass->pass change is not a flip: two flips only on pass,fail,pass; and chains cut by a digest are counted per segment
C=$T/c10; mkrun $C 1 a 2026-01-01T01 $S 0 k1 ok; mkrun $C 2 b 2026-01-01T02 $S 0 k1 ok; mkrun $C 3 c 2026-01-01T03 $S 1 k1 "boom"; mkrun $C 4 d 2026-01-01T04 $S 0 k1 ok
run build --cache $C --repo "$T/none" --out $T/o10.tsv >/dev/null 2>&1
check "flip-count-transitions-only" "$(rows $T/o10.tsv | awk -F'\t' '$5==2 && $6==3 {f=1} END{exit !f}'; echo $?)"

# 7. the artifact parser
D=$T/dl; mkdir -p $D/shard-0 $D/shard-1 $D/fast-lines
printf 'v3\tselftest:%s\tbash x\t1\t5\tsha\tutc\t1\tcommit+clean\t9-1\t3\tFAIL case-q nope\tenv\trun\n' $S >$D/shard-0/results.tsv
printf 'v2\tselftest:old\tbash y\t1\t5\tsha\tutc\t1\tc\t9-1\t3\tx\n' >>$D/shard-0/results.tsv
printf 'v1\t%s\tabc123abc123\t9-1\n' $S >$D/shard-0/cache-keys.tsv
printf 'v3\tgate:lint\tmake lint\t0\t5\tsha\tutc\t1\tc\t9-1\t0\tlint ok\tenv\trun\n' >$D/fast-lines/results.tsv
out=$(python3 -I -B -c '
import importlib.util, sys
sp = importlib.util.spec_from_file_location("fl", sys.argv[1]); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
for r in m.parse_downloaded(sys.argv[2]): print("|".join(map(str, r)))
' "$subject" $D)
check "parse-failing-line" "$(grep -qxF "$S|1|abc123abc123|FAIL case-q nope" <<<"$out"; echo $?)"
check "parse-gate-line" "$(grep -qxF 'gate:lint|0|-|lint ok' <<<"$out"; echo $?)"
check "parse-skips-non-v3" "$(grep -q 'old' <<<"$out"; [ $? -ne 0 ]; echo $?)"

echo "$ok ok, $bad failed"
echo "gate-count: $ok"
[ "$bad" -eq 0 ]
