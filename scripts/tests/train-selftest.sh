#!/usr/bin/env bash
# train-selftest.sh -- scripts/train.sh on a scratch repo (never the real tree), under 30 s:
#   1. three branches whose registries (mutation baseline, weights tsv), README count and counts.json all conflict are merged, the
#      conflicts auto-resolved (union, dedupe of a suite both sides added, counts --write), the gates ok and the worktree removed;
#   2. a code conflict STOPS the run, names the file and both sides' shas, and the later row is not merged;
#   3. a `take=` policy (with and without a path) resolves that same code conflict, and `union=` keeps both sides' lines;
#   4. a failing gate (a baseline row removed) is reported FAIL and stops the run;
#   5. MUTATION: a copy of train.sh with the dedupe step skipped fails the case of (1) (the baseline gate sees the duplicate row);
#   6. train.sh has no push and no flag that pushes.
# The fixture's counts.py and registry-dedupe.py are small stand-ins (the real ones are other branches' files): the subject here
# is train.sh's sequencing, not their parsing. Ends with "N ok".
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../train.sh"
gates="$here/../train-gates.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
ok=0 bad=0
pass() { ok=$((ok + 1)); }
fail() { printf 'FAIL %s\n' "$1"; bad=$((bad + 1)); }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

# ---- fixture
mkdir -p "$tmp/tools"
cat > "$tmp/tools/counts.py" <<'PY'
import json, re, sys
rows = [l for l in open("benchmarks/mutation-baseline.md") if re.match(r"^\| `[^`]+` \| \d+ \|", l)]
n = len({l.split("|")[1].strip() for l in rows})
want_r = re.sub(r"selftests: \d+", "selftests: %d" % n, open("README.md").read())
want_j = json.dumps({"selftests": n}) + "\n"
if sys.argv[1] == "--write":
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
mkdir -p "$tmp/mut"; cp "$gates" "$tmp/mut/train-gates.sh"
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

printf '%s ok, %s failed\n' "$ok" "$bad"
[[ $bad -eq 0 ]]
