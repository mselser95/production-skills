#!/usr/bin/env bash
# eval-power-selftest.sh -- proves benchmarks/eval/power.py: a known per-task p is recovered, a zero-variance cell does not
# crash, rows of different skill trees are never pooled, the exact test is two-sided, false-promotion risk is the closed form.
# Hermetic (synthetic rows, seeded). One line per case, then "N ok, M failed". Exit 0 | 1.
# Mutations (copies of the subject): MUT:pool-trees (drop skill_sha from the cell key) must break the no-pooling case;
# MUT:two-sided (Fisher p summed over one tail only) must break the symmetry case.
# provenance: candidate (ttl 2027-03-01) -- pinning: false; the sizing is exact-test arithmetic, the rows are synthetic
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
subject="$here/../../benchmarks/eval/power.py"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/power-st.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
ok=0 failed=0
python3 -I -B - "$tmp" <<'PY'
import json, random, sys
d = sys.argv[1]
def rows(path, specs):
    r = random.Random(41)
    with open(path, "w") as fh:
        for task, arm, sha, p, n in specs:
            for i in range(n):
                fh.write(json.dumps({"host": "codex", "skill": "s", "split": "dev", "task": task, "arm": arm,
                                     "skill_sha": sha, "rep": i, "pass": r.random() < p}) + "\n")
rows(d + "/known.jsonl", [("t1", "skill", "aaaa", 0.3, 600)])
rows(d + "/zero.jsonl", [("t1", "skill", "aaaa", 1.0, 5), ("t1", "bare", "aaaa", 0.0, 5)])
rows(d + "/mixed.jsonl", [("t1", "skill", "aaaa", 0.1, 200), ("t1", "skill", "bbbb", 0.9, 200)])
PY
chk() { # <label> <python expression over j (the json) -> truthy> <file> [subject]
  local out; out="$(python3 -I -B "${4:-$subject}" --json "$3" 2>&1)"
  if printf '%s' "$out" | python3 -I -B -c "import json,sys;j=json.load(sys.stdin);sys.exit(0 if ($2) else 1)" 2>/dev/null
  then ok=$((ok + 1)); echo "ok   $1"; else failed=$((failed + 1)); echo "FAIL $1: $(printf '%s' "$out" | cut -c1-200)"; fi
}
chk "known p=0.3 over 600 reps recovered within 0.06" "abs(j['cells'][0]['p']-0.3)<0.06 and j['cells'][0]['n']==600" "$tmp/known.jsonl"
chk "known p: s2 near p(1-p)=0.21" "abs(j['cells'][0]['s2']-0.21)<0.03" "$tmp/known.jsonl"
chk "zero-variance cells: s2=0, no crash, sizing present" "[c['s2'] for c in j['cells']]==[0.0,0.0] and len(j['sizing'])>0" "$tmp/zero.jsonl"
chk "mixed trees: two cells, both flagged, none pooled to n=400" "len(j['cells'])==2 and all(c['tree_changed'] and c['n']==200 for c in j['cells']) and len(j['tree_changed_groups'])==1" "$tmp/mixed.jsonl"
chk "mixed trees: each tree keeps its own p (0.1 / 0.9)" "[abs(c['p']-q)<0.06 for c,q in zip(sorted(j['cells'],key=lambda c:c['tree']),(0.1,0.9))]==[True,True]" "$tmp/mixed.jsonl"
chk "exact two-sided is symmetric in the arms" "abs(j['sym_check'][0]-j['sym_check'][1])<1e-12 and j['sym_check'][0]>0.3" "$tmp/known.jsonl"
chk "sizing 0.1->0.5: Fisher n in [18,30], McNemar n in [18,32]" "[s for s in j['sizing'] if s['p_bare']==0.1 and s['p_skill']==0.5][0]['n_unpaired'] in range(18,31) and [s for s in j['sizing'] if s['p_bare']==0.1 and s['p_skill']==0.5][0]['n_paired'] in range(18,33)" "$tmp/known.jsonl"
chk "false promotion N=1 at p0=0.5 is 0.25 exactly" "abs([f for f in j['false_promotion'] if f['p0']==0.5 and f['rule'].startswith('N=1')][0]['risk']-0.25)<1e-12" "$tmp/known.jsonl"
chk "false promotion N=3 at p0=0.5 is 0.25 (0.5 x 0.5)" "abs([f for f in j['false_promotion'] if f['p0']==0.5 and f['rule'].startswith('N=3')][0]['risk']-0.25)<1e-12" "$tmp/known.jsonl"
rc=0; python3 -I -B "$subject" "$tmp/nonexistent.jsonl" >/dev/null 2>&1 || rc=$?
if [[ $rc -eq 1 ]]; then ok=$((ok + 1)); echo "ok   unreadable file -> exit 1"; else failed=$((failed + 1)); echo "FAIL unreadable file rc=$rc"; fi
printf '{"x":1}\n' >"$tmp/empty.jsonl"; rc=0; python3 -I -B "$subject" "$tmp/empty.jsonl" >/dev/null 2>&1 || rc=$?
if [[ $rc -eq 2 ]]; then ok=$((ok + 1)); echo "ok   no usable rows -> exit 2"; else failed=$((failed + 1)); echo "FAIL no rows rc=$rc"; fi
# skill_tree_sha: rows that share a repo-history skill_sha but carry different loaded-tree hashes are split
python3 -I -B - "$tmp" <<'PY'
import json, sys
with open(sys.argv[1] + "/tree.jsonl", "w") as fh:
    for t in ("t1111", "t2222"):
        for i in range(10):
            fh.write(json.dumps({"host": "codex", "skill": "s", "split": "dev", "task": "t1", "arm": "skill", "skill_sha": "same", "skill_tree_sha": t, "rep": i, "pass": i % 2 == 0}) + "\n")
PY
chk "shared skill_sha, different skill_tree_sha: two cells, flagged, none pooled" "len(j['cells'])==2 and all(c['tree_changed'] and c['n']==10 for c in j['cells'])" "$tmp/tree.jsonl"
# the tree hash itself (lib/treesha.py)
ts="$here/../../benchmarks/eval/lib/treesha.py"
mkdir -p "$tmp/ra/x" "$tmp/rb/x" "$tmp/rc/deep/x" "$tmp/rd/x/.git"
for d in ra rb rd; do printf 'hello\n' >"$tmp/$d/x/SKILL.md"; done; printf 'hello\n' >"$tmp/rc/deep/x/SKILL.md"
printf 'hellp\n' >"$tmp/rb/x/SKILL.md"; echo junk >"$tmp/rd/x/.git/HEAD"
ta="$(python3 -I -B "$ts" "$tmp/ra")"; tb="$(python3 -I -B "$ts" "$tmp/rb")"; tc="$(python3 -I -B "$ts" "$tmp/rc/deep")"; td="$(python3 -I -B "$ts" "$tmp/rd")"
tcase() { if [[ $2 -eq 0 ]]; then ok=$((ok + 1)); echo "ok   $1"; else failed=$((failed + 1)); echo "FAIL $1 ($ta $tb $tc $td)"; fi; }
if [[ "$ta" =~ ^[0-9a-f]{12}$ && "$ta" != "$tb" ]]; then tcase "two roots differing by one byte hash differently" 0; else tcase "two roots differing by one byte hash differently" 1; fi
cp -R "$tmp/ra" "$tmp/re"
if [[ "$(python3 -I -B "$ts" "$tmp/re")" == "$ta" ]]; then tcase "same content at two paths hashes the same" 0; else tcase "same content at two paths hashes the same" 1; fi
if [[ "$td" == "$ta" ]]; then tcase "VCS metadata dirs are ignored" 0; else tcase "VCS metadata dirs are ignored" 1; fi
# run.sh records it only from EVAL_SKILLS_ROOT (a mutation setting it from the git sha is caught by the row selftest)
# mutations
sed 's/r.get("skill_sha"))$/None)/' "$subject" >"$tmp/mut-pool.py"
sed 's/for a in range(lo, hi + 1) if pm(a) <= pobs \* (1 + 1e-9))  # MUT:two-sided/for a in range(x, hi + 1))/' "$subject" >"$tmp/mut-side.py"
sed 's/d\["skill_sha"\] = d\["skill_tree_sha"\]/pass/' "$subject" >"$tmp/mut-tree.py"
cmp -s "$subject" "$tmp/mut-tree.py" && { failed=$((failed + 1)); echo "FAIL mutation no-tree-sha did not apply"; }
sed 's/h.update(data)/pass/' "$ts" >"$tmp/mut-ts.py"; ta2="$(python3 -I -B "$tmp/mut-ts.py" "$tmp/ra")"; tb2="$(python3 -I -B "$tmp/mut-ts.py" "$tmp/rb")"
ok0=$ok
if [[ "$ta2" == "$tb2" ]]; then tcase "MUT treesha ignoring bytes -> one-byte case RED" 0; else tcase "MUT treesha ignoring bytes -> one-byte case RED" 1; fi
if [[ $ok -gt $ok0 ]]; then echo "MUTATION-RED: treesha-ignoring-bytes"; fi
cmp -s "$subject" "$tmp/mut-pool.py" && { failed=$((failed + 1)); echo "FAIL mutation pool-trees did not apply"; }
cmp -s "$subject" "$tmp/mut-side.py" && { failed=$((failed + 1)); echo "FAIL mutation two-sided did not apply"; }
chk_red() { local out; out="$(python3 -I -B "$3" --json "$2" 2>&1)"
  if printf '%s' "$out" | python3 -I -B -c "import json,sys;j=json.load(sys.stdin);sys.exit(0 if ($4) else 1)" 2>/dev/null
  then failed=$((failed + 1)); echo "FAIL $1: mutation stayed GREEN"; else ok=$((ok + 1)); echo "ok   $1"; fi; }
eval "$(declare -f chk_red | sed '1s/^chk_red/chk_red_core/')"
chk_red() { local ok0=$ok; chk_red_core "$@"; if [[ $ok -gt $ok0 ]]; then echo "MUTATION-RED: $1"; fi; }
chk_red "MUT pool-trees -> mixed-tree case RED" "$tmp/mixed.jsonl" "$tmp/mut-pool.py" "len(j['cells'])==2 and all(c['tree_changed'] and c['n']==200 for c in j['cells'])"
chk_red "MUT one-sided -> symmetry case RED" "$tmp/known.jsonl" "$tmp/mut-side.py" "abs(j['sym_check'][0]-j['sym_check'][1])<1e-12"
chk_red "MUT no-tree-sha grouping -> shared-skill_sha split case RED" "$tmp/tree.jsonl" "$tmp/mut-tree.py" "len(j['cells'])==2 and all(c['tree_changed'] and c['n']==10 for c in j['cells'])"
echo "$ok ok, $failed failed"; [[ $failed -eq 0 ]]
