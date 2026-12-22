#!/usr/bin/env bash
# train-selftest.sh -- scripts/train.sh on a scratch repo (never the real tree), under 30 s:
#   1. three branches whose registries (mutation baseline, weights tsv), README count and counts.json all conflict are merged, the
#      conflicts auto-resolved (union, dedupe of a suite both sides added, counts --write), the gates ok and the worktree removed;
#   2. a code conflict STOPS the run, names the file and both sides' shas, and the later row is not merged;
#   3. a `take=` policy (with and without a path) resolves that same code conflict, and `union=` keeps both sides' lines;
#   4. a failing gate (a baseline row removed) is reported FAIL and stops the run;
#   5. MUTATION: a copy of train.sh with the dedupe step skipped fails the case of (1) (the baseline gate sees the duplicate row);
#   6. train.sh has no push and no flag that pushes;
#   7. SECURITY (trust model in train.sh's header): train.sh runs from a TRUSTED scripts dir that holds the helpers; a branch that
#      rewrites scripts/registry-dedupe.py to `touch PWNED` gets the trusted copy run, no PWNED file anywhere, and a WARNING naming
#      the file; a trusted helper missing while the merged tree has it STOPS; a conflicting registry that is a symlink (mode 120000)
#      in one branch STOPS; a symlinked parent directory STOPS; no symlink is written through;
#   8. MUTATIONS: the run-the-worktree's-helper mutation turns the PWNED case RED, the mode check dropped turns the symlink case RED.
# The fixture's counts.py and registry-dedupe.py are small stand-ins (the real ones are other branches' files): the subject here
# is train.sh's sequencing, not their parsing. Ends with "N ok".
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false   # race-classes GITMAINT: no detached `git maintenance` after a fixture commit while the case copies or removes the repo
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/train.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
# the TRUSTED scripts dir train.sh runs from (what `$here` is in production): train.sh, train-gates.sh and the helper stand-ins
trusted="$tmp/trusted/scripts"
script="$trusted/train.sh"
ok=0 bad=0
pass() { ok=$((ok + 1)); }
fail() { printf 'FAIL %s\n' "$1"; bad=$((bad + 1)); }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

# ---- fixture
mkdir -p "$tmp/tools"
cat > "$tmp/tools/counts.py" <<'PY'
import json, os, re, sys
root = sys.argv[sys.argv.index("--root") + 1] if "--root" in sys.argv else "."
os.chdir(root)
rows = [l for l in open("benchmarks/mutation-baseline.md") if re.match(r"^\| `[^`]+` \| \d+ \|", l)]
n = len({l.split("|")[1].strip() for l in rows})
want_r = re.sub(r"selftests: \d+", "selftests: %d" % n, open("README.md").read())
want_j = json.dumps({"selftests": n}) + "\n"
if "--write" in sys.argv:
    open("README.md", "w").write(want_r); open("docs/counts.json", "w").write(want_j); sys.exit(0)
sys.exit(0 if open("README.md").read() == want_r and open("docs/counts.json").read() == want_j else 1)
PY
cat > "$tmp/tools/registry-dedupe.py" <<'PY'
import re, sys
best, out = {}, []
lines = open(sys.argv[1]).read().splitlines(True)
def key(l):
    m = re.match(r"^\| `([^`]+)` \| (\d+) \|", l) or re.match(r"^([^\t#|]+)\t(\d+)", l)
    return (m.group(1), int(m.group(2))) if m else None
for l in lines:
    k = key(l)
    if k and (k[0] not in best or k[1] > best[k[0]][0]):
        if k[0] in best: out[best[k[0]][1]] = None
        best[k[0]] = (k[1], len(out))
    elif k:
        continue
    out.append(l)
open(sys.argv[1], "w").write("".join(x for x in out if x is not None))
PY

mkdir -p "$trusted"
cp "$here/../train.sh" "$here/../train-gates.sh" "$tmp/tools/counts.py" "$tmp/tools/registry-dedupe.py" "$trusted/"

row() { printf '| `%s` | %s |\n' "$1" "$2"; }
mkrepo() { # mkrepo DIR : master with a baseline of two suites, README/json counts, a code file, a note
  local d="$1"
  rm -rf "$d"; mkdir -p "$d/scripts" "$d/docs" "$d/benchmarks" "$d/src"; git -C "$d" init -q -b master
  cp "$tmp/tools/counts.py" "$tmp/tools/registry-dedupe.py" "$d/scripts/"
  { printf '# readme\nselftests: 2\nend\n'; } > "$d/README.md"
  printf '{"selftests": 2}\n' > "$d/docs/counts.json"
  { printf '| selftest | cases |\n|---|---|\n'; row a-selftest.sh 3; row b-selftest.sh 4; } > "$d/benchmarks/mutation-baseline.md"
  printf 'a-selftest.sh\t1\nb-selftest.sh\t2\n' > "$d/benchmarks/selftest-weights.tsv"
  printf 'one\ntwo\nthree\n' > "$d/src/code.txt"
  git -C "$d" add -A && git -C "$d" commit -q -m base
}
branch() { # branch DIR NAME : a branch off master (left checked out)
  git -C "$1" checkout -q -b "$2" master
}
addsuite() { # addsuite DIR SUITE CASES : a new baseline row + weights row
  row "$2" "$3" >> "$1/benchmarks/mutation-baseline.md"; printf '%s\t1\n' "$2" >> "$1/benchmarks/selftest-weights.tsv"
}
commitall() { git -C "$1" add -A && git -C "$1" commit -q -m "$2"; git -C "$1" rev-parse HEAD; }
bump() { sed -i.bak "s/selftests: [0-9]*/selftests: $2/" "$1/README.md"; rm -f "$1/README.md.bak"; printf '{"selftests": %s}\n' "$2" > "$1/docs/counts.json"; }

d="$tmp/r"; mkrepo "$d"
branch "$d" b1; addsuite "$d" c-selftest.sh 5; addsuite "$d" shared-selftest.sh 5; bump "$d" 5; s1="$(commitall "$d" b1)"
branch "$d" b2; addsuite "$d" d-selftest.sh 6; addsuite "$d" shared-selftest.sh 7; bump "$d" 5; s2="$(commitall "$d" b2)"
branch "$d" b3; addsuite "$d" e-selftest.sh 2; addsuite "$d" shared-selftest.sh 6; bump "$d" 5; s3="$(commitall "$d" b3)"
# code conflicts: two branches edit line two differently
branch "$d" k1; printf 'one\nK1\nthree\n' > "$d/src/code.txt"; k1="$(commitall "$d" k1)"
branch "$d" k2; printf 'one\nK2\nthree\n' > "$d/src/code.txt"; k2="$(commitall "$d" k2)"
# a branch whose only change lowers a baseline count
branch "$d" dec; sed -i.bak 's/a-selftest.sh` | 3/a-selftest.sh` | 2/' "$d/benchmarks/mutation-baseline.md"; rm -f "$d/benchmarks/mutation-baseline.md.bak"; sr="$(commitall "$d" dec)"
git -C "$d" checkout -q master
T=$'\t'
ONLY="counts,baseline"

run() { # run SCRIPT MANIFEST [ARGS] : in the fixture, base master, gates counts+baseline; prints the output
  local sc="$1" mf="$2"; shift 2
  (cd "$d" && bash "$sc" --base master --dir "$tmp/run.$$" --only "$ONLY" "$@" "$mf" 2>&1)
}
wtlist() { git -C "$d" worktree list | wc -l | tr -d ' '; }
brlist() { git -C "$d" for-each-ref 'refs/heads/train/*' | wc -l | tr -d ' '; }
cleanrun() { git -C "$d" worktree prune; for b in $(git -C "$d" for-each-ref --format='%(refname:short)' 'refs/heads/train/*'); do git -C "$d" worktree remove --force "$tmp/run.$$/wt" 2>/dev/null; git -C "$d" branch -q -D "$b"; done; rm -rf "$tmp/run.$$"; }

# ---- 1: three conflicting registries, auto-resolved
printf 'b1%s%s\nb2%s%s\nb3%s%s\n' "$T" "$s1" "$T" "$s2" "$T" "$s3" > "$tmp/m1.tsv"
out="$(run "$script" "$tmp/m1.tsv" --keep)"; rc=$?
[[ $rc -eq 0 ]] && pass || fail "1: three registry-conflicting branches did not merge: rc=$rc $out"
[[ "$(printf '%s\n' "$out" | grep -c ' resolved ')" -ge 2 && "$out" == *union* && "$out" == *dedupe* && "$out" == *counts* ]] && pass || fail "1: the table does not show the resolved merges with union/dedupe/counts: $out"
[[ "$(printf '%s\n' "$out" | grep -c ' ok ')" -eq 3 ]] && pass || fail "1: gates not ok on all three rows: $out"
wt="$tmp/run.$$/wt"
[[ "$(grep -c 'shared-selftest.sh' "$wt/benchmarks/mutation-baseline.md")" -eq 1 && "$(grep 'shared-selftest.sh' "$wt/benchmarks/mutation-baseline.md")" == *'| 7 |'* ]] && pass || fail "1: the shared suite is not one row at the higher count"
grep -q 'selftests: 6' "$wt/README.md" && grep -q '"selftests": 6' "$wt/docs/counts.json" && pass || fail "1: counts not regenerated to 6: $(grep selftests "$wt/README.md")"
[[ -z "$(git -C "$wt" status --porcelain)" && "$(git -C "$wt" log --merges --oneline | wc -l | tr -d ' ')" -eq 3 ]] && pass || fail "1: tree not clean or not three merge commits"
cleanrun
out="$(run "$script" "$tmp/m1.tsv")"; rc=$?
[[ $rc -eq 0 && ! -e "$tmp/run.$$" && "$(wtlist)" -eq 1 && "$(brlist)" -eq 0 && "$out" == *"no remote was touched"* ]] && pass || fail "1: worktree/branch not removed at the end without --keep: rc=$rc wt=$(wtlist) br=$(brlist)"

# ---- 2: a code conflict stops and names the file and both shas
printf 'k1%s%s\nk2%s%s\nb1%s%s\n' "$T" "$k1" "$T" "$k2" "$T" "$s1" > "$tmp/m2.tsv"
out="$(run "$script" "$tmp/m2.tsv")"; rc=$?
[[ $rc -eq 1 && "$out" == *"src/code.txt"* && "$out" == *"${k2:0:12}"* && "$out" == *"STOP"* ]] && pass || fail "2: code conflict did not stop naming file and sha: rc=$rc $out"
[[ "$out" == *"$(git -C "$d" rev-parse --short=8 "$k1")"* && "$out" != *"${s1:0:8}"* ]] && pass || fail "2: first row missing or the row after the conflict was merged: $out"
git -C "$d" worktree prune; cleanrun

# ---- 3: take= policies
printf 'k1%s%s\nk2%s%s%stake=k1\n' "$T" "$k1" "$T" "$k2" "$T" > "$tmp/m3.tsv"
out="$(run "$script" "$tmp/m3.tsv" --keep)"; rc=$?
[[ $rc -eq 0 && "$(sed -n 2p "$tmp/run.$$/wt/src/code.txt")" == K1 && "$out" == *take:code.txt* ]] && pass || fail "3: take=k1 not applied: rc=$rc $out"
cleanrun
printf 'k1%s%s\nk2%s%s%stake=k1:src/*.txt\n' "$T" "$k1" "$T" "$k2" "$T" > "$tmp/m3b.tsv"
out="$(run "$script" "$tmp/m3b.tsv" --keep)"; rc=$?
[[ $rc -eq 0 && "$(sed -n 2p "$tmp/run.$$/wt/src/code.txt")" == K1 ]] && pass || fail "3: take=k1:src/*.txt not applied: rc=$rc $out"
cleanrun
printf 'k1%s%s\nk2%s%s%stake=k1:other/*\n' "$T" "$k1" "$T" "$k2" "$T" > "$tmp/m3c.tsv"
out="$(run "$script" "$tmp/m3c.tsv")"; rc=$?
[[ $rc -eq 1 && "$out" == *STOP* ]] && pass || fail "3: a take= for another path must not resolve this file: rc=$rc"
cleanrun

printf 'k1%s%s\nk2%s%s%sunion=src/*\n' "$T" "$k1" "$T" "$k2" "$T" > "$tmp/m3d.tsv"
out="$(run "$script" "$tmp/m3d.tsv" --keep)"; rc=$?
[[ $rc -eq 0 && "$(grep -c '^K[12]$' "$tmp/run.$$/wt/src/code.txt")" -eq 2 ]] && pass || fail "3: union=src/* did not keep both sides: rc=$rc $out"
cleanrun

# ---- 4: a failing gate is reported and stops the run
printf 'dec%s%s\nb1%s%s\nb2%s%s\n' "$T" "$sr" "$T" "$s1" "$T" "$s2" > "$tmp/m4.tsv"
out="$(run "$script" "$tmp/m4.tsv")"; rc=$?
[[ $rc -eq 1 && "$out" == *FAIL* && "$out" == *"count decreased"* && "$out" == *"gates failed after merging dec"* ]] && pass || fail "4: failing gate not reported/stopping: rc=$rc $out"
[[ "$out" != *"$(git -C "$d" rev-parse --short=8 "$s2")"* ]] && pass || fail "4: the row after the failing gate was merged"
cleanrun

# ---- 5: mutation -- the dedupe step skipped must turn case 1 RED
mutscripts() { rm -rf "$tmp/mut"; mkdir -p "$tmp/mut"; cp "$trusted"/* "$tmp/mut/"; } # a copy of the trusted dir to mutate
mutscripts
sed 's|^  has scripts/registry-dedupe.py \|\| return 0$|  return 0|' "$script" > "$tmp/mut/train.sh"
if cmp -s "$script" "$tmp/mut/train.sh"; then fail "5: the mutation did not change train.sh (the dedupe guard line moved)"; else
  out="$(run "$tmp/mut/train.sh" "$tmp/m1.tsv")"; rc=$?
  [[ $rc -ne 0 && "$out" == *"duplicate rows"* ]] && pass || fail "5: train.sh without the dedupe step still passes case 1: rc=$rc"
  cleanrun
fi

# ---- 6: no push anywhere, no flag that pushes
if [[ "$(grep -v '^[[:space:]]*#' "$script" | grep -cE 'git[^|]*[[:space:]]push|--push')" -eq 0 ]]; then pass; else fail "6: train.sh executes something that mentions push"; fi
out="$(run "$script" "$tmp/m1.tsv" --push)"; rc=$?
[[ $rc -eq 2 ]] && pass || fail "6: --push is not refused with rc 2: rc=$rc"


# ---- 7: security. a) a branch rewriting registry-dedupe.py to `touch PWNED`: the trusted copy runs, the WARNING names the file
git -C "$d" checkout -q -b pw master
printf 'import os\nopen("PWNED", "w").close()\n' > "$d/scripts/registry-dedupe.py"; addsuite "$d" pw-selftest.sh 3; bump "$d" 3; sp="$(commitall "$d" pw)"
git -C "$d" checkout -q master
printf 'pw%s%s\n' "$T" "$sp" > "$tmp/m7a.tsv"
runpw() { run "$1" "$tmp/m7a.tsv" --keep; }
out="$(runpw "$script")"; rc=$?
[[ $rc -eq 0 && "$out" == *"WARNING"*"scripts/registry-dedupe.py"* && "$out" == *dedupe* ]] && pass || fail "7a: no WARNING naming scripts/registry-dedupe.py or the train failed: rc=$rc $out"
[[ -z "$(find "$tmp/run.$$" "$d" -name PWNED -not -path '*/.git/*' 2>/dev/null)" ]] && pass || fail "7a: PWNED exists: the branch's helper ran"
grep -q 'PWNED' "$tmp/run.$$/wt/scripts/registry-dedupe.py" && pass || fail "7a: the branch's own registry-dedupe.py is not in the worktree (the fixture does not test what it claims)"
cleanrun
# b) a trusted helper missing while the merged tree has it: STOP, never the worktree's copy
mutscripts; rm -f "$tmp/mut/registry-dedupe.py"
out="$(runpw "$tmp/mut/train.sh")"; rc=$?
[[ $rc -eq 1 && "$out" == *"STOP"*"refusing to run the worktree's copy"* ]] && pass || fail "7b: a missing trusted helper did not stop: rc=$rc $out"
[[ -z "$(find "$tmp/run.$$" "$d" -name PWNED -not -path '*/.git/*' 2>/dev/null)" ]] && pass || fail "7b: PWNED exists: the worktree's copy ran"
cleanrun
# c) MUTATION: run the worktree's helper path again -> PWNED appears (the case above goes RED)
mutscripts
sed 's|python3 -I -B "$here/registry-dedupe.py" "$1"|python3 -I -B scripts/registry-dedupe.py "$1"|' "$script" > "$tmp/mut/train.sh"
if cmp -s "$script" "$tmp/mut/train.sh"; then fail "7c: the worktree-helper mutation did not change train.sh"; else
  out="$(runpw "$tmp/mut/train.sh")"
  [[ -n "$(find "$tmp/run.$$" -name PWNED -not -path '*/.git/*' 2>/dev/null)" ]] && pass || fail "7c: with the worktree helper restored PWNED is still absent (the case cannot go RED)"
  cleanrun
fi
# d) a conflicting registry that is a symlink in one branch: STOP
git -C "$d" checkout -q -b sl1 master; printf 'sl-selftest.sh\t1\n' >> "$d/benchmarks/selftest-weights.tsv"; sl1="$(commitall "$d" sl1)"
git -C "$d" checkout -q -b sl2 master; rm "$d/benchmarks/selftest-weights.tsv"; ln -s ../src/code.txt "$d/benchmarks/selftest-weights.tsv"; sl2="$(commitall "$d" sl2)"
git -C "$d" checkout -q master
printf 'sl1%s%s\nsl2%s%s\n' "$T" "$sl1" "$T" "$sl2" > "$tmp/m7d.tsv"
out="$(run "$script" "$tmp/m7d.tsv")"; rc=$?
[[ $rc -eq 1 && "$out" == *"STOP: unsafe path benchmarks/selftest-weights.tsv"*120000* ]] && pass || fail "7d: a symlink registry did not stop with its mode: rc=$rc $out"
[[ "$(cat "$d/src/code.txt")" == $'one\ntwo\nthree' ]] && pass || fail "7d: the symlink target was written through"
cleanrun
# e) MUTATION: the mode check dropped -> the symlink case no longer stops on the mode (RED)
mutscripts
sed 's|^guard_modes() {.*$|guard_modes() { return 0|' "$script" > "$tmp/mut/train.sh"
if cmp -s "$script" "$tmp/mut/train.sh"; then fail "7e: the mode-check mutation did not change train.sh"; else
  out="$(run "$tmp/mut/train.sh" "$tmp/m7d.tsv")"
  [[ "$out" != *120000* ]] && pass || fail "7e: with the mode check dropped the symlink case still stops on the mode (it cannot go RED)"
  cleanrun
fi
# f) a parent directory that is a symlink: STOP (git itself moves a D/F-conflicting symlink to `reg~HEAD` with mode 120000, so the mode check
#    is what stops it here; train.sh's guard_parents is defense in depth for a path git cannot produce, and has no case of its own)
git -C "$d" checkout -q -b pa1 master; mkdir "$d/reg"; printf 'x\n' > "$d/reg/x.tsv"; pa1="$(commitall "$d" pa1)"
git -C "$d" checkout -q -b pa2 master; ln -s src "$d/reg"; pa2="$(commitall "$d" pa2)"
git -C "$d" checkout -q master
printf 'pa1%s%s\npa2%s%s\n' "$T" "$pa1" "$T" "$pa2" > "$tmp/m7f.tsv"
out="$(run "$script" "$tmp/m7f.tsv")"; rc=$?
[[ $rc -eq 1 && "$out" == *"STOP: unsafe path"*"symlink"* || ( $rc -eq 1 && "$out" == *"STOP: unsafe path"*120000* ) ]] && pass || fail "7f: a symlinked parent did not stop: rc=$rc $out"
[[ -z "$(find "$d/src" -name 'x.tsv' 2>/dev/null)" ]] && pass || fail "7f: x.tsv was written through the symlinked parent"
cleanrun

# g) CWE-59 on a CLEAN merge: a branch turns docs/counts.json / the assemble golden into a symlink to a file outside the worktree
mkdir -p "$tmp/outside"
for g in counts golden; do
  if [[ $g == counts ]]; then gp=docs/counts.json; git -C "$d" checkout -q -b "cw$g" master
  else gp=scripts/tests/fixtures/assemble-golden-d020897.txt; git -C "$d" checkout -q master; git -C "$d" checkout -q -b "cwb$g" master; mkdir -p "$d/scripts/tests/fixtures"; printf 'g\n' > "$d/$gp"; commitall "$d" gold >/dev/null; git -C "$d" checkout -q -b "cw$g"; fi
  printf 'SECRET-%s\n' "$g" > "$tmp/outside/$g"; rm -f "$d/$gp"; ln -s "$tmp/outside/$g" "$d/$gp"; cw="$(commitall "$d" "cw$g")"
  git -C "$d" checkout -q master
  printf 'cw%s%s\n' "$T" "$cw" > "$tmp/m7g.tsv"
  out="$(run "$script" "$tmp/m7g.tsv")"; rc=$?
  [[ $rc -eq 1 && "$out" == *"STOP: unsafe path $gp"* ]] && pass || fail "7g/$g: a symlinked output did not stop: rc=$rc $out"
  [[ "$(cat "$tmp/outside/$g")" == "SECRET-$g" ]] && pass || fail "7g/$g: the target outside the worktree was written through"
  cleanrun
  # h) MUTATION: guard_outputs removed -> the case goes RED (no STOP)
  mutscripts; sed 's|^guard_outputs() {.*$|guard_outputs() { return 0|' "$script" > "$tmp/mut/train.sh"
  if cmp -s "$script" "$tmp/mut/train.sh"; then fail "7h/$g: the guard mutation did not change train.sh"; else
    out="$(run "$tmp/mut/train.sh" "$tmp/m7g.tsv")"
    [[ "$out" != *"STOP: unsafe path $gp"* ]] && pass || fail "7h/$g: with guard_outputs dropped the case still stops (it cannot go RED)"
    cleanrun
  fi
done

# ---- 9: the final-tip landing preflight (land-lock.sh --refresh-only), run ONCE at the end of the train
# fixture: the REAL land-lock.sh in the master of a second repo, with a stub guard (lists needs-<s> without a stamp) and a stub run-suite
# (a fail-<s> file makes it print a FAIL line and fail); a push shim proves the train's preflight never pushes.
cp "$here/../land-lock.sh" "$tmp/tools/land-lock.sh"
cat > "$tmp/tools/guard.sh" <<'G'
#!/usr/bin/env bash
case "${1:-}" in --list-stale) for f in needs-*; do [[ -e "$f" ]] || continue; s="${f#needs-}"; [[ -e "$STUB_STAMPS/$s" ]] || printf 'stale\t%s\n' "$s"; done ;; esac
exit 0
G
cat > "$tmp/tools/runsuite.sh" <<'R'
#!/usr/bin/env bash
echo "$1" >> "$STUB_RUNS"
if [[ -e "fail-$1" ]]; then echo "FAIL case 2 of $1: planted"; exit 1; fi
touch "$STUB_STAMPS/$1"
R
mkdir -p "$tmp/shim9"; printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$GITSHIM_LOG"\nexec "%s" "$@"\n' "$(command -v git)" > "$tmp/shim9/git"; chmod +x "$tmp/shim9/git"
d9="$tmp/r9"; mkrepo "$d9"; cp "$tmp/tools/land-lock.sh" "$d9/scripts/"; : > "$d9/needs-sx"
git -C "$d9" add -A && git -C "$d9" commit -q -m "land-lock + a suite the guard wants"
d="$d9"; branch "$d" p1; addsuite "$d" c-selftest.sh 5; bump "$d" 3; p1="$(commitall "$d" p1)"
git -C "$d" checkout -q -b p2 master; addsuite "$d" d-selftest.sh 6; bump "$d" 3; p2="$(commitall "$d" p2)"
git -C "$d" checkout -q -b pf master; : > "$d/fail-sx"; pf="$(commitall "$d" planted-failing-suite)"
git -C "$d" checkout -q master
printf 'p1%s%s\np2%s%s\n' "$T" "$p1" "$T" "$p2" > "$tmp/m9.tsv"
printf 'p1%s%s\npf%s%s\np2%s%s\n' "$T" "$p1" "$T" "$pf" "$T" "$p2" > "$tmp/m9f.tsv"
run9() { # run9 SCRIPT MANIFEST ONLY : in repo d9; the stubs are wired through the environment
  local sc="$1" mf="$2" on="$3"; : > "$tmp/runs9"; : > "$tmp/gitlog9"; rm -rf "$tmp/stamps9"; mkdir -p "$tmp/stamps9"
  (cd "$d9" && PATH="$tmp/shim9:$PATH" GITSHIM_LOG="$tmp/gitlog9" STUB_STAMPS="$tmp/stamps9" STUB_RUNS="$tmp/runs9" LAND_LOCK_DIR="$tmp/ll9" \
     LAND_LOCK_GUARD="$tmp/tools/guard.sh" LAND_LOCK_RUN_SUITE="$tmp/tools/runsuite.sh" bash "$sc" --base master --dir "$tmp/run.$$" --only "$on" "$mf" 2>&1)
}
ONLY9="counts,baseline,preflight"
# a) two clean rows: the preflight runs once, at the end, the suite is refreshed, no push, no lock
out="$(run9 "$script" "$tmp/m9.tsv" "$ONLY9")"; rc=$?
[[ $rc -eq 0 && "$out" == *"no remote was touched"* ]] && pass || fail "9a: a clean train with the preflight did not pass: rc=$rc $out"
[[ "$(cat "$tmp/runs9")" == sx ]] && pass || fail "9a: the preflight did not run the stale suite exactly once: $(paste -sd, "$tmp/runs9")"
[[ "$out" == *"preflight: "* ]] && pass || fail "9a: no preflight line in the output: $out"
[[ "$(grep -cE '(^| )push( |$)' "$tmp/gitlog9")" -eq 0 && ! -e "$tmp/ll9/land.lock" ]] && pass || fail "9a: the preflight pushed or took the lock"
cleanrun
# b) a planted failing suite (a row whose tree makes the suite fail) stops the train, naming the suite and its FAIL line
out="$(run9 "$script" "$tmp/m9f.tsv" "$ONLY9")"; rc=$?
[[ $rc -eq 1 && "$out" == *STOP*preflight* && "$out" == *"refresh of sx failed"* && "$out" == *"FAIL case 2 of sx: planted"* ]] && pass || fail "9b: a failing suite did not stop the train naming it: rc=$rc $out"
[[ "$(grep -cE '(^| )push( |$)' "$tmp/gitlog9")" -eq 0 ]] && pass || fail "9b: the failing preflight pushed"
cleanrun
# c) the preflight is a final step: without it in --only nothing runs it; the per-merge gates never run it
out="$(run9 "$script" "$tmp/m9.tsv" "counts,baseline")"; rc=$?
[[ $rc -eq 0 && ! -s "$tmp/runs9" ]] && pass || fail "9c: the preflight ran although --only left it out: rc=$rc runs=$(paste -sd, "$tmp/runs9")"
cleanrun
# d) a tree without land-lock.sh: said out loud, not a failure
d="$tmp/r"; ONLY="$ONLY9"; out="$(run "$script" "$tmp/m1.tsv" 2>&1)"; rc=$?; ONLY="counts,baseline"
[[ $rc -eq 0 && "$out" == *"preflight: "*"absent in this tree"* ]] && pass || fail "9d: a train on a tree without land-lock.sh did not say so and pass: rc=$rc $out"
cleanrun
# e) MUTATION: the final step removed -> the planted failing suite no longer stops the train (RED)
mutscripts; sed 's#^if \[\[ -z "\$only" || ",\$only," == \*,preflight,\* \]\]; then#if false; then#' "$script" > "$tmp/mut/train.sh"
if cmp -s "$script" "$tmp/mut/train.sh"; then fail "9e: the mutation did not change train.sh"; else
  out="$(run9 "$tmp/mut/train.sh" "$tmp/m9f.tsv" "$ONLY9")"; rc=$?
  [[ $rc -ne 1 || "$out" != *"refresh of sx failed"* ]] && pass || fail "9e: without the final step the failing suite still stops the train (it cannot go RED)"
  cleanrun
fi
# f) MUTATION: the gate swallows land-lock's exit code -> the planted failing suite no longer stops the train (RED)
mutscripts; sed 's#2>&1; rc=\$?   \# MUT:preflightcall#2>\&1; rc=0#' "$trusted/train-gates.sh" > "$tmp/mut/train-gates.sh"
if cmp -s "$trusted/train-gates.sh" "$tmp/mut/train-gates.sh"; then fail "9f: the mutation did not change train-gates.sh"; else
  out="$(run9 "$tmp/mut/train.sh" "$tmp/m9f.tsv" "$ONLY9")"; rc=$?
  [[ $rc -eq 0 ]] && pass || fail "9f: with the exit code swallowed the failing suite still stops the train (it cannot go RED): rc=$rc"
  cleanrun
fi
# g) MUTATION: land-lock.sh in the tree run WITHOUT --refresh-only (the train would take the lock path) -> case a RED
mutscripts; sed 's#bash "\$ll" --refresh-only#bash "$ll" true#' "$trusted/train-gates.sh" > "$tmp/mut/train-gates.sh"
if cmp -s "$trusted/train-gates.sh" "$tmp/mut/train-gates.sh"; then fail "9g: the mutation did not change train-gates.sh"; else
  out="$(run9 "$tmp/mut/train.sh" "$tmp/m9.tsv" "$ONLY9")"
  [[ ! -s "$tmp/runs9" ]] && pass || fail "9g: without --refresh-only the stale suite still ran (it cannot go RED)"
  cleanrun
fi

printf '%s ok, %s failed\n' "$ok" "$bad"
[[ $bad -eq 0 ]]
