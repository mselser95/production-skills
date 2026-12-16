#!/usr/bin/env bash
# selftest.sh -- proves the routing gate can fail, and that the proof is not vacuous.
#   1. unmodified copy of the real descriptions           -> check.py passes against the committed baseline
#   2. prod-ops's description rewritten to swallow prod-incident's requests -> FAIL naming
#      prod-incident and the pair prod-incident->prod-ops
#   3. mutant check.py whose verdict is forced to 0       -> the swallow case is NOT red any more, which is
#      exactly what step 2's assertion would catch: proves the assertion bites
#   4. no baseline / no items                             -> exit 2, never a pass
#   5. compare.py (paired statistics): identical sets, one broken skill flagged after BH, determinism,
#      BH against a hand-computed vector, a pinned paired CI that the unpaired-bootstrap mutant changes,
#      and `check.py --write-baseline` refusing a significant held-out regression
# Hermetic: python3 + bash only, scratch under mktemp, nothing written to the tree.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/routing-selftest.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
pass=0 bad=0
ok_()  { printf '  ok   %s\n' "$1"; pass=$((pass + 1)); }
bad_() { printf '  BAD  %s\n       %s\n' "$1" "$2"; bad=$((bad + 1)); }
py() { python3 -I -B "$@"; }

mkdir "$tmp/skills" "$tmp/mut"
for d in "$root"/prod-*/; do
  n="$(basename "$d")"; [[ -f "$d/SKILL.md" ]] || continue
  mkdir "$tmp/skills/$n"; cp "$d/SKILL.md" "$tmp/skills/$n/SKILL.md"
done
[[ -d "$tmp/skills/prod-ops" && -d "$tmp/skills/prod-incident" ]] || { echo "routing selftest: skills not found under $root" >&2; exit 2; }
check="$here/check.py"; items="$here/items.jsonl"; base="$here/baseline.json"
run() { py "$1" --skills-dir "$2" --items "$items" --baseline "$base" 2>&1; }

out="$(run "$check" "$tmp/skills")"; rc=$?
if [[ $rc -eq 0 ]]; then ok_ "real descriptions pass against the committed baseline"
else bad_ "real descriptions pass against the committed baseline" "rc=$rc: $(printf '%s' "$out" | tr '\n' '|' | cut -c1-300)"; fi

# swallow: append prod-incident's own description, twice, to prod-ops's description
py - "$tmp/skills" <<'PY'
import re, sys
d = sys.argv[1]
def desc(n):
    t = open(f"{d}/{n}/SKILL.md").read()
    m = re.search(r"^description: >\n((?:[ \t]+.*\n)+)", t, re.M)
    return " ".join(x.strip() for x in m.group(1).splitlines())
swallow = " ".join([desc("prod-incident")] * 2)
t = open(f"{d}/prod-ops/SKILL.md").read()
t2 = re.sub(r"^(description: >\n(?:[ \t]+.*\n)+)", lambda m: m.group(1) + "  " + swallow + "\n", t, count=1, flags=re.M)
assert t2 != t
open(f"{d}/prod-ops/SKILL.md", "w").write(t2)
PY
out="$(run "$check" "$tmp/skills")"; rc=$?
if [[ $rc -eq 1 && "$out" == *"recall of prod-incident"* && "$out" == *"prod-incident->prod-ops"* ]]; then
  ok_ "swallowed neighbour: gate fails naming prod-incident and the pair prod-incident->prod-ops"
else bad_ "swallowed neighbour is caught" "rc=$rc: $(printf '%s' "$out" | tr '\n' '|' | cut -c1-400)"; fi

# mutation: the verdict of the gate forced to pass.  The swallow case must then NOT fail; if it still
# fails, the mutation did not hit the gate and step 2's assertion would be vacuous.
sed 's/^        return 1$/        return 0/' "$check" > "$tmp/mut/check.py"
cp "$here/score.py" "$here/compare.py" "$tmp/mut/"
if cmp -s "$check" "$tmp/mut/check.py"; then bad_ "mutant is a real change" "sed did not alter check.py (the gate line moved)"
else
  out="$(run "$tmp/mut/check.py" "$tmp/skills")"; rc=$?
  if [[ $rc -eq 0 ]]; then ok_ "always-pass mutant lets the swallow through (so the swallow assertion above is non-vacuous)"
  else bad_ "always-pass mutant lets the swallow through" "rc=$rc: mutation missed the gate"; fi
fi

# cannot run -> exit 2, not 0
py "$check" --skills-dir "$tmp/skills" --items "$items" --baseline "$tmp/none.json" >/dev/null 2>&1; rc=$?
[[ $rc -eq 2 ]] && ok_ "missing baseline exits 2" || bad_ "missing baseline exits 2" "rc=$rc"
mkdir "$tmp/empty"
py "$check" --skills-dir "$tmp/empty" --items "$items" --baseline "$base" >/dev/null 2>&1; rc=$?
[[ $rc -eq 2 ]] && ok_ "no skills exits 2" || bad_ "no skills exits 2" "rc=$rc"

# held-out output carries numbers only: no item text of a held-out item may appear in the scorer output
txt="$(py "$here/score.py")"; leak=0
while IFS= read -r line; do [[ -n "$line" && "$txt" == *"$line"* ]] && leak=1; done < <(py - "$items" <<'PY'
import json, sys
for l in open(sys.argv[1]):
    o = json.loads(l)
    if o["split"] == "heldout": print(o["request"][:30])
PY
)
[[ $leak -eq 0 ]] && ok_ "held-out request text never printed" || bad_ "held-out request text never printed" "a held-out request appeared in score.py output"

# ---- compare.py: paired statistics --------------------------------------------------------------------------
cmp="$here/compare.py"
mkdir "$tmp/sA" "$tmp/sB"
for d in "$root"/prod-*/; do
  n="$(basename "$d")"; [[ -f "$d/SKILL.md" ]] || continue
  mkdir "$tmp/sA/$n" "$tmp/sB/$n"; cp "$d/SKILL.md" "$tmp/sA/$n/"; cp "$d/SKILL.md" "$tmp/sB/$n/"
done
py - "$tmp/sB" <<'PY'
import re, sys
p = sys.argv[1] + "/prod-ops/SKILL.md"
t = open(p).read()
t2 = re.sub(r"^(description: >\n)(?:[ \t]+.*\n)+", r"\1  Zzyzx quux flibber.\n", t, count=1, flags=re.M)
assert t2 != t
open(p, "w").write(t2)
PY
same="$(py "$cmp" --a "dir:$tmp/sA" --b "dir:$tmp/sA" 2>&1)"
if [[ "$same" == *"diff +0.000  95% CI [+0.000, +0.000]"*"McNemar exact p 1.0000"* && "$same" != *FLAGGED* && "$same" == *"heldout"*"p 1.0000"* ]]; then
  ok_ "identical sets: difference 0, CI contains 0, McNemar p = 1, nothing flagged"
else bad_ "identical sets give a null comparison" "$(printf '%s' "$same" | tr '\n' '|' | cut -c1-400)"; fi
brk="$(py "$cmp" --a "dir:$tmp/sA" --b "dir:$tmp/sB" 2>&1)"
if [[ "$brk" == *"dev flagged after BH (adj p < 0.05): prod-ops"* && "$brk" == *"prod-ops: recall"*"FLAGGED"* && "$(printf '%s' "$brk" | grep -c FLAGGED)" == 1 ]]; then
  ok_ "one skill's description broken: that skill (prod-ops) is flagged after BH, no other"
else bad_ "a broken skill is flagged after BH, others not" "$(printf '%s' "$brk" | tr '\n' '|' | cut -c1-500)"; fi
[[ "$brk" == "$(py "$cmp" --a "dir:$tmp/sA" --b "dir:$tmp/sB" 2>&1)" ]] && ok_ "two runs of compare.py are byte-identical" || bad_ "compare.py is deterministic" "two runs differ"

# BH against a hand-computed vector: p = .01 .04 .03 .005 (m=4); sorted .005 .01 .03 .04 x m/rank = .02 .02 .04 .04, already monotone
py - "$here" <<'PY' && ok_ "Benjamini-Hochberg matches the hand-computed adjusted p-values" || bad_ "Benjamini-Hochberg matches the hand-computed answer" "see above"
import sys
sys.path.insert(0, sys.argv[1])
import compare
got = compare.benjamini_hochberg([0.01, 0.04, 0.03, 0.005])
want = [0.02, 0.04, 0.04, 0.02]
assert all(abs(g - w) < 1e-12 for g, w in zip(got, want)), got
assert abs(compare.binom_two_sided(0, 8) - 2 / 256) < 1e-15            # exact McNemar: 0 of 8 discordant one way
assert compare.binom_two_sided(0, 0) == 1.0 and compare.binom_two_sided(3, 6) == 1.0
PY

# pinned paired CI.  a: 20 right, 20 wrong; b: the same plus 8 of the wrong ones fixed, none lost.  Paired, the
# difference can never be negative, so the lower bound is +0.075; a bootstrap that resamples a and b
# independently (the dropped-pairing mutant) is wider and its lower bound is not the same.
ci='import sys; sys.path.insert(0, sys.argv[1]); import compare; a = [1]*20 + [0]*20; b = [1]*28 + [0]*12; print(compare.bootstrap_ci(a, b))'
got="$(py -c "$ci" "$here")"
[[ "$got" == "(0.075, 0.325)" ]] && ok_ "paired bootstrap CI of a known vector is pinned: $got" || bad_ "paired bootstrap CI is pinned" "got $got"
sed 's/^        idx_b = idx$/        idx_b = [rng.randrange(n) for _ in range(n)]/' "$cmp" > "$tmp/mut/compare.py"
cp "$here/score.py" "$tmp/mut/score.py" 2>/dev/null
if cmp -s "$cmp" "$tmp/mut/compare.py"; then bad_ "unpaired mutant is a real change" "sed did not alter compare.py"
else
  mgot="$(py -c "$ci" "$tmp/mut")"
  if [[ "$mgot" != "(0.075, 0.325)" && "$mgot" != "" ]]; then ok_ "dropping the pairing (independent resampling) changes the CI to $mgot: the pinned case is RED"
  else bad_ "unpaired mutant changes the pinned CI" "mutant gave '$mgot'"; fi
fi

# check.py --write-baseline is gated by the paired comparison (previous numbers come from dir:sA)
cp "$base" "$tmp/b-ok.json"; cp "$base" "$tmp/b-bad.json"
out="$(py "$check" --skills-dir "$tmp/sA" --items "$items" --baseline "$tmp/b-ok.json" --write-baseline --prev-ref "dir:$tmp/sA" 2>&1)"; rc=$?
if [[ $rc -eq 0 && "$(grep -c '"ref"' "$tmp/b-ok.json")" == 1 ]]; then ok_ "--write-baseline with no regression is recorded, with its ref"
else bad_ "--write-baseline with no regression is recorded" "rc=$rc: $(printf '%s' "$out" | tr '\n' '|' | cut -c1-300)"; fi
out="$(py "$check" --skills-dir "$tmp/sB" --items "$items" --baseline "$tmp/b-bad.json" --write-baseline --prev-ref "dir:$tmp/sA" 2>&1)"; rc=$?
if [[ $rc -eq 1 && "$out" == *"paired 95% CI lower bound"* && "$(cmp -s "$base" "$tmp/b-bad.json" && echo same)" == same ]]; then
  ok_ "--write-baseline refuses a significant held-out regression and leaves the baseline untouched"
else bad_ "--write-baseline refuses a significant regression" "rc=$rc: $(printf '%s' "$out" | tr '\n' '|' | cut -c1-300)"; fi
py -c 'import json, sys; d = json.load(open(sys.argv[1])); d.pop("ref", None); json.dump(d, open(sys.argv[2], "w"))' "$base" "$tmp/b-noref.json"
out="$(py "$check" --skills-dir "$tmp/sA" --items "$items" --baseline "$tmp/b-noref.json" --write-baseline 2>&1)"; rc=$?
[[ $rc -eq 2 && "$out" == *"records no \`ref\`"* ]] && ok_ "--write-baseline over a baseline with no ref and no --prev-ref exits 2" || bad_ "no ref and no --prev-ref exits 2" "rc=$rc: $out"

# 6. the sealed held-out batch (heldout-2.jsonl): lint passes on the real files, each way of breaking the seal
#    or the size is RED, and live.py refuses the batch without --heldout (exit 2, no model call)
hl="$here/heldout-lint.py"
hd="$tmp/hd"; mkdir "$hd" "$tmp/notes"; cp "$here/heldout-2.jsonl" "$here/heldout-2.provenance.json" "$here/items.jsonl" "$hd/"
hrun() { py "$hl" --dir "$hd" --skills-dir "$root" --notes-dir "$tmp/notes" 2>&1; }
out="$(hrun)"; rc=$?
[[ $rc -eq 0 ]] && ok_ "heldout-2: lint passes ($(printf '%s' "$out" | tail -1))" || bad_ "heldout-2 lint passes" "rc=$rc: $out"
hmut() {  # <name> <expected text> <python edit on dir hd>
  cp "$here/heldout-2.jsonl" "$here/heldout-2.provenance.json" "$hd/"; rm -rf "$tmp/notes"; mkdir "$tmp/notes" "$tmp/notes/cycles"
  py -c "$3" "$hd" "$tmp/notes"
  local o r; o="$(hrun)"; r=$?
  if [[ $r -eq 1 && "$o" == *"$2"* ]]; then ok_ "heldout-2: $1 is RED"; else bad_ "heldout-2: $1 is RED" "rc=$r: $(printf '%s' "$o" | head -3 | tr '\n' '|')"; fi
}
hmut "a skill under 10 items" "need >= 10" 'import sys,json
p=sys.argv[1]+"/heldout-2.jsonl"; L=open(p).read().splitlines(); i=[k for k,l in enumerate(L) if "\"expected\": \"prod-ops\"" in l][0]; del L[i]; open(p,"w").write("\n".join(L)+"\n")'
hmut "an unsealed split" "split must be heldout" 'import sys
p=sys.argv[1]+"/heldout-2.jsonl"; t=open(p).read().replace("\"heldout\"","\"dev\"",1); open(p,"w").write(t)'
hmut "a request copied from the dev items" "duplicates an items.jsonl request" 'import sys,json
d=sys.argv[1]; r=json.loads(open(d+"/items.jsonl").readline())["request"]; L=[json.loads(l) for l in open(d+"/heldout-2.jsonl")]; L[0]["request"]=r; open(d+"/heldout-2.jsonl","w").write("".join(json.dumps(o)+"\n" for o in L))'
hmut "a live result that prints a batch id" "seen:" 'import sys
open(sys.argv[1]+"/live-x.tsv","w").write("h2-007\tprod-ops\n")'
hmut "an A/B consumed twice" "consumed twice" 'import sys,json
d=sys.argv[1]; p=json.load(open(d+"/heldout-2.provenance.json")); r={"ab":"x","date":"2026-12-17","commit":"abc1234"}; p["consumed"]=[r,r]; json.dump(p,open(d+"/heldout-2.provenance.json","w"))'
hmut "a batch claimed unseen without the claim" "no_live_model_saw must be true" 'import sys,json
d=sys.argv[1]; p=json.load(open(d+"/heldout-2.provenance.json")); p["no_live_model_saw"]=False; json.dump(p,open(d+"/heldout-2.provenance.json","w"))'
mkdir -p "$tmp/hl"; cp "$here/live.py" "$here/score.py" "$tmp/hl/"
out="$(py "$tmp/hl/live.py" --skills-dir "$tmp/skills" --items "$here/heldout-2.jsonl" --split heldout --model-cmd false --cache-dir "$tmp/hl/c" --dry-run 2>&1)"; rc=$?
[[ $rc -eq 2 && "$out" == *"sealed"* && ! -d "$tmp/hl/c" ]] && ok_ "heldout-2: live.py refuses the batch without --heldout (exit 2, no cache, no call)" || bad_ "heldout-2 sealed without the flag" "rc=$rc: $out"

echo "routing selftest: $pass ok, $bad bad"
[[ $bad -eq 0 ]]
