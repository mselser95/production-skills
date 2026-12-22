#!/usr/bin/env bash
# suite-stamp-carry-selftest.sh -- a suite stamp (scripts/suite-stamp.sh) stays valid across UPSTREAM-ONLY changes, and ONLY those.
# Rule (header of suite-stamp.sh, notes/cycles/2026-12-14-stamp-upstream-carry.md): the stamp records its commit C; with the digest changed it is
# still valid iff C is an ancestor of HEAD, every differing input path was changed upstream (merge-base(C,origin/master)..origin/master), none of
# them was also changed by the branch up to C, and each holds exactly the upstream content the branch has merged. Residual risk (a semantic
# interaction of disjoint upstream and branch changes) is post-push CI's, documented, not tested here.
# STAMP=<file> swaps suite-stamp.sh for a mutation proof. The p117 replay drives the REAL pre-push guard.
# Provenance: derived from the task "carry stamps across upstream-only merges" of 2026-12-14 (one agent re-ran ~8 min of suites 4 times in ~70 min).
# provenance: candidate; ttl: 2027-03-14; pinning: true
# Exit: 0 all cases ok - 1 a case failed - 2 cannot run.
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0 GIT_CONFIG_KEY_2=gc.autoDetach GIT_CONFIG_VALUE_2=false  # no detached git maintenance in a temp repo that is later copied/removed (race-classes-selftest GITMAINT)
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
stampsh="${STAMP:-$root/scripts/suite-stamp.sh}"
guard="$root/scripts/prepush-guard.sh"
[[ -f "$guard" && -f "$stampsh" && -f "$root/scripts/run-suite.sh" ]] || { echo "FAIL: missing scripts" >&2; exit 2; }
for v in $(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p'); do case "$v" in GIT_EDITOR|GIT_PAGER|GIT_SSH|GIT_SSH_COMMAND|GIT_ASKPASS|GIT_TERMINAL_PROMPT) ;; *) unset "$v" ;; esac; done
unset PREPUSH_HEAVY PREPUSH_SUITE_BUDGET PREPUSH_WALL_BUDGET PREPUSH_IN_WT SUITE_STAMP_DIR SUITE_STAMP_UPSTREAM CI GITHUB_ACTIONS
T="$(mktemp -d "${TMPDIR:-/tmp}/suite-carry.XXXXXX")" || exit 2
# hermetic: the guard's red-master check must never read live master state; a green stub (real exit contract) is what it sees. A selftest that tests the check itself lives in prepush-guard-selftest.sh.
printf '#!/usr/bin/env bash\necho success\nexit 0\n' > "$T/ci-green.sh"; export PREPUSH_CI_STATUS="$T/ci-green.sh" # MUT:hermetic
trap '[ -n "${KEEP:-}" ] || rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
CASES=0; FAILED=0
check() { CASES=$((CASES + 1)); if [[ "$2" == "$3" ]]; then printf '  ok   %-92s %s\n' "$1" "$3"; else printf '  FAIL %-92s expected=%s actual=%s\n' "$1" "$2" "$3"; FAILED=$((FAILED + 1)); fi; }

F="$T/f"; git init -q -b master "$F" || exit 2
cd "$F" || exit 2
mkdir -p scripts benchmarks s
cp "$guard" scripts/prepush-guard.sh; cp "$stampsh" scripts/suite-stamp.sh; cp "$root/scripts/run-suite.sh" scripts/
printf 's/w-selftest.sh\t999\n' > benchmarks/selftest-weights.tsv
printf 's/w-selftest.sh\t.\n' > benchmarks/suite-inputs.tsv      # whole tree: the case that made every merge stale
printf 's/w-selftest.sh\ta.txt\tb.txt\tc.txt\td.txt\n' > benchmarks/prepush-extra-inputs.tsv   # the guard LISTS it for these files; its stamp stays keyed on `.`
printf '#!/usr/bin/env bash\nexit 0\n' > s/w-selftest.sh
for f in a b c d; do printf "%s1\n%s2\n%s3\n" $f $f $f > "$f.txt"; done
git add -A && git commit -q -m base || exit 2
base=$(git rev-parse HEAD)
commit() { git add -A && git commit -q -m "$1"; }
upstream() { git update-ref refs/remotes/origin/master "$1"; }       # origin/master := that commit
stamp() { bash scripts/run-suite.sh s/w-selftest.sh >/dev/null 2>&1; }
clear() { rm -rf "$(git rev-parse --git-common-dir)/suite-stamps"; }   # each case starts with no stamps: any stamp of the suite may carry
verdict() { bash scripts/suite-stamp.sh check s/w-selftest.sh 2>/dev/null; }
# upm "file" "text": a master commit changing one file, built on master's tip without disturbing the branch checkout
master_commit() { local br; br=$(git rev-parse --abbrev-ref HEAD); git checkout -q master && echo "$2" > "$1" && commit "up $1 $2" && upstream master; git checkout -q "$br"; }
upstream "$base"

echo "-- case 1: stamp, then an upstream-only merge"
git checkout -q -b feat; echo br > b.txt; commit branchedit; stamp
check "freshly stamped: valid" valid "$(verdict)"
master_commit a.txt up1; git merge -q --no-edit origin/master
check "upstream changed a.txt, merged into the branch: the stamp is still VALID (carried)" valid "$(verdict)"

echo "-- case 2: stamp, then a branch edit"
echo more >> b.txt; commit afterstamp
check "the branch edited b.txt after stamping (committed): STALE" stale "$(verdict)"
git reset -q --hard HEAD~1
check "back to the stamped state plus the merge: valid again" valid "$(verdict)"
echo dirty >> b.txt
check "an UNCOMMITTED branch edit: STALE" stale "$(verdict)"
git checkout -q -- b.txt
echo new > e.txt
check "a new untracked file on the branch: STALE" stale "$(verdict)"
rm e.txt

clear
echo "-- case 3: upstream and branch both changed one path"
git checkout -q master; git checkout -q -B feat3 "$base"; echo X > a.txt; commit branchA; stamp
check "stamped on a branch that already edited a.txt: valid" valid "$(verdict)"
git checkout -q master; echo Y > a.txt; commit upY; upstream master; git checkout -q feat3; git merge -q --no-edit -X theirs origin/master
check "upstream also rewrote a.txt, conflict resolved to upstream's content (overlap with the branch's own edit): STALE" stale "$(verdict)"
git checkout -q master; git reset -q --hard "$base"; upstream "$base"; git checkout -q -B feat3b "$base"; echo br > b.txt; commit br; stamp
sed -i.bak 1s/.*/late/ a.txt; rm a.txt.bak; commit branchAlate            # the branch edits a.txt AFTER stamping...
git checkout -q master; sed -i.bak 3s/.*/up/ a.txt; rm a.txt.bak; commit upA; upstream master; git checkout -q feat3b; git merge -q --no-edit origin/master
check "a.txt edited by the branch after stamping AND upstream: STALE (content is not upstream's)" stale "$(verdict)"

clear
echo "-- case 4: a stamp on a tree that is not in the branch's history"
git checkout -q master; git reset -q --hard "$base"; upstream "$base"
git checkout -q -B other "$base"; echo o > c.txt; commit other; stamp
git checkout -q -B feat4 "$base"; echo br > b.txt; commit br4
check "stamp taken on a commit that is not an ancestor: STALE" stale "$(verdict)"

clear
echo "-- case 5: a failed stamp is never carried"
git checkout -q master; git reset -q --hard "$base"; upstream "$base"; git checkout -q -B feat5 "$base"; echo br > b.txt; commit br5
printf '#!/usr/bin/env bash\nexit 3\n' > s/w-selftest.sh; commit failing; bash scripts/run-suite.sh s/w-selftest.sh >/dev/null 2>&1
printf '#!/usr/bin/env bash\nexit 0\n' > s/w-selftest.sh; git checkout -q -- s/w-selftest.sh 2>/dev/null; git reset -q --hard HEAD
git checkout -q master; echo u > d.txt; commit up5; upstream master; git checkout -q feat5; git merge -q --no-edit origin/master
check "a stamp with rc 3 stays refused after an upstream merge (stale, never valid)" stale "$(verdict)"
git checkout -q master; git reset -q --hard "$base"; upstream "$base"

clear
echo "-- p117 replay: stamp, merge 3 later master commits, the REAL guard accepts without re-running"
git checkout -q -B p117 "$base"; echo shard > b.txt; commit shardrebalance; stamp
git checkout -q master; echo 1 > a.txt; commit m1; echo 2 > c.txt; commit m2; echo 3 > d.txt; commit m3; upstream master
git checkout -q p117; git merge -q --no-edit origin/master
PREPUSH_SUITE_BUDGET=120 PREPUSH_HEAVY=ok bash scripts/prepush-guard.sh --base "$(git merge-base HEAD "$base")" --head HEAD > "$T/g" 2>&1; echo $? > "$T/g.rc"
check "guard with PREPUSH_HEAVY=ok after 3 upstream commits merged: accepted on evidence, exit 0" "0 yes" "$(cat "$T/g.rc") $(grep -qF 'accepted on evidence: 1 suite(s)' "$T/g" && echo yes || echo no)"
echo more >> b.txt; commit lateedit
PREPUSH_SUITE_BUDGET=120 PREPUSH_HEAVY=ok bash scripts/prepush-guard.sh --base "$base" --head HEAD > "$T/g2" 2>&1; echo $? > "$T/g2.rc"
check "the same push after one more BRANCH edit: the guard refuses (stale stamp)" "1 yes" "$(cat "$T/g2.rc") $(grep -qF 's/w-selftest.sh: stale stamp' "$T/g2" && echo yes || echo no)"

clear
echo "-- two worktrees stamp one suite on different trees (stamps live in the shared .git)"
git checkout -q master; git reset -q --hard "$base"; upstream "$base"; git checkout -q -B wtA "$base"; echo A > b.txt; commit wtA
WT="$T/wt"; git worktree add -q -b wtB "$WT" "$base" || exit 2
stamp
( cd "$WT" && echo B > c.txt && git add -A && git commit -q -m wtB && bash scripts/run-suite.sh s/w-selftest.sh >/dev/null 2>&1 )
check "worktree A's stamp survives worktree B stamping the same suite on another tree" valid "$(verdict)"
check "worktree B's stamp is valid for B's own tree" valid "$(cd "$WT" && bash scripts/suite-stamp.sh check s/w-selftest.sh 2>/dev/null)"
git worktree remove --force "$WT"

clear
reset_master() { git checkout -q master; git reset -q --hard "$base"; upstream "$base"; }
echo "-- CONTENT carry (p219): no ancestry, no clean anchor; every differing input must be upstream's tip content and not the branch's"
reset_master; git checkout -q -B r1 "$base"; echo br > b.txt; commit br; stamp
master_commit a.txt up1
git rebase -q origin/master
check "REBASED onto the new master (the stamped commit is no longer an ancestor): still VALID" valid "$(verdict)"
echo more >> b.txt
check "rebased, then an UNCOMMITTED edit of an input: STALE" stale "$(verdict)"
git checkout -q -- b.txt; commit_msg=late; echo more >> b.txt; commit "$commit_msg"
check "rebased, then a COMMITTED branch edit of an input: STALE" stale "$(verdict)"

clear
reset_master; git checkout -q -B u1 "$base"; echo br > b.txt; commit bru; echo scratch > scratch.log   # untracked, under the `.` row, at stamp time: no clean anchor, no commit rule
stamp
master_commit a.txt up2; git merge -q --no-edit origin/master
check "an UNTRACKED file present at stamp time, then an upstream-only merge: VALID (the commit rule alone would refuse)" valid "$(verdict)"
echo mine > e.txt
check "... and a NEW untracked input file after stamping: STALE" stale "$(verdict)"
rm e.txt scratch.log
check "... the scratch file removed again: STALE (its removal is a change the branch made)" stale "$(verdict)"

clear
reset_master; git checkout -q -B s1 "$base"; echo br > b.txt; commit s1a; echo br2 >> b.txt; commit s1b; stamp
master_commit c.txt up3; git reset -q --soft "$base"; commit squashed; git merge -q --no-edit origin/master
check "SQUASHED branch plus an upstream-only change: VALID" valid "$(verdict)"

clear
reset_master; git checkout -q -B both1 "$base"; echo X > a.txt; echo br > b.txt; commit both; stamp
master_commit a.txt Y
git rebase -q -X ours origin/master 2>/dev/null
check "a.txt edited upstream AND on the branch, rebase resolved to upstream's content (a.txt == upstream tip): STALE" "stale $(git show HEAD:a.txt)" "$(verdict) $(cat a.txt)"

clear
reset_master; git checkout -q -B now1 "$base"; echo br > b.txt; commit now1; stamp
master_commit a.txt Y2; echo Y2 > a.txt
check "the branch writes upstream's NEW a.txt content by hand (uncommitted, upstream not merged): STALE (the branch owns that path)" stale "$(verdict)"
git checkout -q -- a.txt

clear
reset_master; git checkout -q -B drop1 "$base"; echo br > b.txt; commit drop1; pre=$(git rev-parse HEAD)
master_commit a.txt Y3; git merge -q --no-edit origin/master; stamp
check "stamped with upstream's a.txt change merged: valid" valid "$(verdict)"
git checkout -q -B drop1b "$pre"
check "the branch no longer holds upstream's a.txt change (old foreign content present): STALE" stale "$(verdict)"

clear
reset_master; git checkout -q -B drop2 "$base"; echo br > b.txt; commit drop2; pre=$(git rev-parse HEAD)
master_commit n.txt new; git merge -q --no-edit origin/master; stamp
git checkout -q -B drop2b "$pre"
check "the branch no longer holds a file upstream added (it is absent here, present upstream): STALE" stale "$(verdict)"

clear
echo "-- backwards compatibility: a stamp without a manifest is judged by the commit rule alone"
reset_master; git checkout -q -B old1 "$base"; echo br > b.txt; commit old1; stamp
rm -rf "$(git rev-parse --git-common-dir)/suite-stamps/manifests"
master_commit a.txt up4; git merge -q --no-edit origin/master
check "an OLD-format stamp (no manifest), upstream-only merge: VALID by the commit rule" valid "$(verdict)"
git checkout -q -B old1b "$base"; echo br > b.txt; commit old1b2; master_commit a.txt up5; git rebase -q origin/master
check "an OLD-format stamp after a rebase: STALE (no content carry without a manifest)" stale "$(verdict)"

# MUTATION PROOFS (p758): a planted change to the upstream-carry rule in scripts/suite-stamp.sh must flip the verdict `check` gives. Each mutant lives in its
# own fresh scratch-directory root, is INSERT-ONLY (the original line stays) and goes through the shared lib (anchor exactly once, not identical, not a duplicate,
# parses). Each is also offered as a CRASH (a syntax error planted on its own line) and as a NEUTER (replacement == original): the lib must REFUSE both,
# so neither can print MUTATION-RED. The stamps are OLD-format (manifest removed) so the commit rule alone decides, never the content carry.
# shellcheck source=lib/mutant.sh
source "$root/scripts/tests/lib/mutant.sh"
mut_init || exit 2
scn_carry() { # SCRIPT KIND(branch-also|content): a stamp at C, then upstream changes a.txt; print `check`
  local sc=$1 kind=$2 d; d=$(mktemp -d "$T/mm.XXXXXX") || return 99
  ( cd "$d" && git init -q -b master . && mkdir -p scripts benchmarks s && cp "$sc" scripts/suite-stamp.sh \
    && printf 's/w-selftest.sh\t.\n' > benchmarks/suite-inputs.tsv && printf '#!/usr/bin/env bash\nexit 0\n' > s/w-selftest.sh \
    && printf 'a1\na2\n' > a.txt && printf 'b1\nb2\n' > b.txt && git add -A && git commit -q -m base && git update-ref refs/remotes/origin/master HEAD \
    && git checkout -q -b feat && { case $kind in branch-also) echo X > a.txt ;; *) echo br > b.txt ;; esac; } && git commit -q -am branchedit \
    && bash scripts/suite-stamp.sh write s/w-selftest.sh 0 >/dev/null 2>&1 && rm -rf "$(git rev-parse --git-common-dir)/suite-stamps/manifests" \
    && git checkout -q master && echo Y > a.txt && git commit -q -am upa && git update-ref refs/remotes/origin/master HEAD && git checkout -q feat \
    && git merge -q --no-edit -X theirs origin/master >/dev/null 2>&1 && { [[ $kind != content ]] || echo Z > a.txt; } \
    && bash scripts/suite-stamp.sh check s/w-selftest.sh 2>/dev/null )
}
mcase() { # NAME ANCHOR REPLACEMENT WANT_RC WANT_TEXT SCENARIO_ARGS...: the proof, its crash, its neuter
  local name=$1 a=$2 r=$3 wrc=$4 wt=$5 d; shift 5
  d=$(mktemp -d "$T/mp.XXXXXX") || exit 2
  CASES=$((CASES + 1))
  if mut_make "$root/scripts/suite-stamp.sh" "$d/suite-stamp.sh" "$a" "$r"; then
    mut_expect "$name" "$wrc" "$wt" -- scn_carry "$d/suite-stamp.sh" "$@" || FAILED=$((FAILED + 1))
  else FAILED=$((FAILED + 1)); fi
  d=$(mktemp -d "$T/mc.XXXXXX") || exit 2
  check "mutation $name: the CRASH variant (syntax error planted) is refused, never RED" refused "$(mut_make "$root/scripts/suite-stamp.sh" "$d/suite-stamp.sh" "$a" "$r"$'\n@@@ ( syntax error' >/dev/null 2>&1 && echo made || echo refused)"
  d=$(mktemp -d "$T/mn.XXXXXX") || exit 2
  check "mutation $name: the NEUTER variant (replacement == original) is refused, never RED" refused "$(mut_make "$root/scripts/suite-stamp.sh" "$d/suite-stamp.sh" "$a" "$a" >/dev/null 2>&1 && echo made || echo refused)"
}
ctl=$(scn_carry "$root/scripts/suite-stamp.sh" branch-also); check "control, the real script: the branch changed a.txt too (resolved to upstream's content): STALE" stale "$ctl"
ctl=$(scn_carry "$root/scripts/suite-stamp.sh" content); check "control, the real script: a.txt differs from the upstream content: STALE" stale "$ctl"
# 1. the "the branch changed it too" rule dropped -> a path both sides touched is carried
mcase branch-also-changed-dropped 'if [[ -n "$b" ]]; then ! grep -Fxq -- "$p" <<<"$b" || return 1; fi' 'b=; if [[ -n "$b" ]]; then ! grep -Fxq -- "$p" <<<"$b" || return 1; fi' 0 valid branch-also
# 2. the "content must be upstream's" rule dropped -> a hand-written a.txt is carried as if it were upstream's
mcase upstream-content-check-dropped '[[ "$wh" == "$mh" ]] || return 1 ' 'wh=$mh; [[ "$wh" == "$mh" ]] || return 1 ' 0 valid content
mut_cleanup
echo
echo "suite-stamp-carry-selftest: $CASES cases, $FAILED failed"
[[ $FAILED == 0 ]]
