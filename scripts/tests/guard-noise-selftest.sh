#!/usr/bin/env bash
# guard-noise-selftest.sh -- benchmarks/guard-noise/report.py on a 5-row corpus and two fake guards (2 reasons):
# counts per reason, the --base delta, a row whose reason changes is listed, allow->ask / ask->allow rows, a
# non-allow row ignored; plus a mutation of a COPY of the tool's delta logic (sign flipped) goes RED.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tool="$here/../../benchmarks/guard-noise/report.py"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/guard-noise-selftest.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
pass=0 bad=0
ok()   { pass=$((pass+1)); printf '  ok    %s\n' "$1"; }
fail() { bad=$((bad+1)); printf '  FAIL  %s\n' "$1"; }
[[ -f "$tool" ]] || { echo "guard-noise selftest: missing $tool"; exit 1; }

# commands: a1 a2 a3 a4 a5; the base asks a1,a2 (R1), a3 (R2); the new guard asks a1 (R1), a2 (R2), a4 (R2).
cat > "$tmp/base.py" <<'PY'
M = {"a1": "R1", "a2": "R1", "a3": "R2"}
def decide(command, cwd=None):
    r = M.get(command)
    return None if r is None else "destructive-guard: FOUND x\nwhy. Confirm it is intended. [reason: %s]" % r
PY
cat > "$tmp/new.py" <<'PY'
M = {"a1": "R1", "a2": "R2", "a4": "R2"}
def decide(command, cwd=None):
    r = M.get(command)
    return None if r is None else "destructive-guard: FOUND x\nwhy. Confirm it is intended. [reason: %s]" % r
PY
printf '# c\nallow\t-\ts:1\ta1\nallow\t-\ts:2\ta2\nallow\t-\ts:3\ta3\nallow\t-\ts:4\ta4\nallow\t-\ts:5\ta5\nask\t-\ts:6\ta1\n' > "$tmp/c.tsv"

check() { # check TOOL : prints OK or the first violated property
python3 -I - "$1" "$tmp" <<'PY'
import json, subprocess, sys
tool, tmp = sys.argv[1:3]
def run(*args):
    p = subprocess.run([sys.executable, "-I", tool] + list(args) + ["--json"], capture_output=True, text=True)
    if p.returncode != 0: print("tool rc=%d %s" % (p.returncode, p.stderr[-200:])); sys.exit(0)
    return json.loads(p.stdout)
d = run(tmp + "/new.py", tmp + "/c.tsv")
if d["allow_rows"] != 5: print("allow rows %d, want 5" % d["allow_rows"]); sys.exit(0)
if d["counts"] != {"R1": 1, "R2": 2}: print("counts %r" % d["counts"]); sys.exit(0)
d = run(tmp + "/new.py", tmp + "/c.tsv", "--base", tmp + "/base.py")
if d["base_counts"] != {"R1": 2, "R2": 1}: print("base counts %r" % d["base_counts"]); sys.exit(0)
if d["delta"] != {"R1": -1, "R2": 1}: print("delta %r" % d["delta"]); sys.exit(0)
if [r["line"] for r in d["allow_to_ask"]] != [5]: print("allow->ask %r" % d["allow_to_ask"]); sys.exit(0)
if [r["line"] for r in d["ask_to_allow"]] != [4]: print("ask->allow %r" % d["ask_to_allow"]); sys.exit(0)
if [(r["line"], r["was"], r["now"]) for r in d["reason_changed"]] != [(3, "R1", "R2")]: print("reason changed %r" % d["reason_changed"]); sys.exit(0)
print("OK")
PY
}

r="$(check "$tool")"
[[ "$r" == OK ]] && ok "2 reasons: counts, delta, moved rows, the changed-reason row" || fail "tool: $r"

python3 -I "$tool" "$tmp/new.py" "$tmp/c.tsv" --base "$tmp/base.py" > "$tmp/txt" 2>&1; rc=$?
grep -q '^R2 ' "$tmp/txt" && grep -q 'R1 -> R2' "$tmp/txt" && [[ $rc -eq 0 ]] && ok "text report lists the delta table and the changed row" || fail "text report rc=$rc"

sed 's/d\[k\]: cc.get(k, 0) - bc.get(k, 0)/d[k]: bc.get(k, 0) - cc.get(k, 0)/; s/delta = {k: cc.get(k, 0) - bc.get(k, 0)/delta = {k: bc.get(k, 0) - cc.get(k, 0)/' "$tool" > "$tmp/m1.py"
cmp -s "$tool" "$tmp/m1.py" && fail "mutation 1 did not change the tool"
r="$(check "$tmp/m1.py")"; [[ "$r" != OK ]] && ok "mutation: delta sign flipped -> RED ($r)" || fail "mutation 1 stayed green"
sed 's/and cur\[n\] != base\[n\])/and False)/' "$tool" > "$tmp/m2.py"
cmp -s "$tool" "$tmp/m2.py" && fail "mutation 2 did not change the tool"
r="$(check "$tmp/m2.py")"; [[ "$r" != OK ]] && ok "mutation: changed-reason rows dropped -> RED ($r)" || fail "mutation 2 stayed green"

printf '%d ok, %d failed\n' "$pass" "$bad"
[[ $bad -eq 0 ]]
