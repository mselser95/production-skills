#!/usr/bin/env bash
# eval-interval-selftest.sh -- proves the per-cell exact Clopper-Pearson 95% interval of benchmarks/eval/power.py: textbook values,
# the k=0 / k=n edges, the interval contains p_hat, N=1 is wide, and the rendered summary prints N and the interval for every cell.
# Hermetic. One line per case, then "N ok, M failed". Exit 0 | 1.
# Mutations (copies of the subject): MUT:no-render (the summary drops the interval) and MUT:point (interval collapses to p_hat).
# provenance: candidate (ttl 2027-03-01) -- pinning: false; the values are the published Clopper-Pearson table entries
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
subject="$here/../../benchmarks/eval/power.py"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/interval-st.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
ok=0 failed=0
python3 -I -B - "$tmp" <<'PY'
import json, sys
d = sys.argv[1]
with open(d + "/rows.jsonl", "w") as fh:
    for task, arm, k, n in (("t1", "skill", 5, 10), ("t2", "skill", 1, 1), ("t3", "bare", 0, 3), ("t4", "bare", 3, 3)):
        for i in range(n):
            fh.write(json.dumps({"host": "codex", "skill": "s", "split": "dev", "task": task, "arm": arm,
                                 "skill_sha": "aaaa", "rep": i, "pass": i < k}) + "\n")
PY
chk() { # <label> <python expr over j> [subject]
  local out; out="$(python3 -I -B "${3:-$subject}" --json "$tmp/rows.jsonl" 2>&1)"
  if printf '%s' "$out" | python3 -I -B -c "import json,sys;j=json.load(sys.stdin);c={x['task']:x['ci95'] for x in j['cells']};sys.exit(0 if ($2) else 1)" 2>/dev/null
  then ok=$((ok + 1)); echo "ok   $1"; else failed=$((failed + 1)); echo "FAIL $1: $(printf '%s' "$out" | cut -c1-160)"; fi
}
chk "5/10 -> [0.187, 0.813] (textbook)" "abs(c['t1'][0]-0.1871)<1e-3 and abs(c['t1'][1]-0.8129)<1e-3"
chk "1/1 (N=1) -> [0.025, 1.0]: one rep cannot exclude 2.5%" "abs(c['t2'][0]-0.025)<1e-3 and c['t2'][1]==1.0"
chk "0/3 -> lower 0, upper 0.708" "c['t3'][0]==0.0 and abs(c['t3'][1]-0.7076)<1e-3"
chk "3/3 -> lower 0.292, upper 1" "abs(c['t4'][0]-0.2924)<1e-3 and c['t4'][1]==1.0"
chk "every interval contains p_hat" "all(x['ci95'][0]<=x['p']<=x['ci95'][1] for x in j['cells'])"
render() { python3 -I -B "${1:-$subject}" "$tmp/rows.jsonl" 2>&1; }
if [[ "$(render | grep -c 'ci95=\[')" -eq 4 ]]; then ok=$((ok + 1)); echo "ok   summary prints n and ci95 on all 4 cells"; else failed=$((failed + 1)); echo "FAIL summary lacks ci95"; fi
# per-variant cells (--by-variant) carry the interval too
python3 -I -B - "$tmp" <<'PY'
import json, sys
d = sys.argv[1]
with open(d + "/vrows.jsonl", "w") as fh:
    for var, k in (("a", 4), ("b", 1)):
        for i in range(5):
            fh.write(json.dumps({"host": "codex", "skill": "s", "split": "dev", "task": "tv", "arm": "skill",
                                 "skill_sha": "aaaa", "rep": i, "pass": i < k, "prompt_variant": var}) + "\n")
PY
vout="$(python3 -I -B "$subject" --by-variant "$tmp/vrows.jsonl" 2>&1 | grep -c 'tv@[ab].*ci95=\[')"
if [[ "$vout" == 2 ]]
then ok=$((ok + 1)); echo "ok   --by-variant cells print ci95 (tv@a, tv@b)"; else failed=$((failed + 1)); echo "FAIL --by-variant cells lack ci95"; fi
sed 's/ci95=\[%.2f,%.2f\] //; s/c\["ci95"\]\[0\], c\["ci95"\]\[1\], //' "$subject" >"$tmp/mut-render.py"
sed 's/return lower, upper$/return k \/ n, k \/ n/' "$subject" >"$tmp/mut-point.py"
for m in render point; do cmp -s "$subject" "$tmp/mut-$m.py" && { failed=$((failed + 1)); echo "FAIL mutation $m did not apply"; }; done
ok0=$ok
if [[ "$(render "$tmp/mut-render.py" | grep -c 'ci95=\[')" -eq 4 ]]; then failed=$((failed + 1)); echo "FAIL MUT no-render stayed GREEN"; else ok=$((ok + 1)); echo "ok   MUT no-render -> summary case RED"; fi
if [[ $ok -gt $ok0 ]]; then echo "MUTATION-RED: no-render"; fi
ok0=$ok
out="$(python3 -I -B "$tmp/mut-point.py" --json "$tmp/rows.jsonl" 2>&1)"
if printf '%s' "$out" | python3 -I -B -c "import json,sys;j=json.load(sys.stdin);c={x['task']:x['ci95'] for x in j['cells']};sys.exit(0 if abs(c['t1'][0]-0.1871)<1e-3 else 1)" 2>/dev/null
then failed=$((failed + 1)); echo "FAIL MUT point stayed GREEN"; else ok=$((ok + 1)); echo "ok   MUT point-interval -> textbook case RED"; fi
if [[ $ok -gt $ok0 ]]; then echo "MUTATION-RED: point-interval"; fi
echo "$ok ok, $failed failed"; [[ $failed -eq 0 ]]
