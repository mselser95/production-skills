#!/usr/bin/env bash
# guard-latency-selftest.sh -- benchmarks/guard-latency/measure.py on a 5-row corpus and a stub guard whose
# decide() sleeps 2 ms: valid stats (sample counts, ordering p50<=p95<=p99<=max, every sample >= the sleep, the
# 10-slowest list, a cold run), and two mutations of a COPY of the tool (the timing loop runs no repeats; the
# timing delta is zeroed) each go RED. It checks the tool, never a host timing threshold.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tool="$here/../../benchmarks/guard-latency/measure.py"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/guard-latency-selftest.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
pass=0 bad=0
ok()   { pass=$((pass+1)); printf '  ok    %s\n' "$1"; }
fail() { bad=$((bad+1)); printf '  FAIL  %s\n' "$1"; }
[[ -f "$tool" ]] || { echo "guard-latency selftest: missing $tool"; exit 1; }

mkdir -p "$tmp/tests"
cat > "$tmp/guard.py" <<'PY'
import sys, time
def decide(command, cwd=None):
    time.sleep(0.002)
    return None
if __name__ == "__main__":
    sys.stdin.read()
PY
printf '# c\nask\trm\tfeature\trm -rf /\nallow\tls\tfeature\tls\n' > "$tmp/tests/commands.tsv"
printf '# c\nallow\t-\ta:1\techo hi\nask\t-\ta:2\tgit push\\nx\n' > "$tmp/tests/heldout-commands.tsv"
printf '# c\nask\tR1\trm\tlisted\tplain\tsrc\trm -rf ~\n' > "$tmp/tests/recall-heldout.tsv"
: > "$tmp/tests/shell-diff-cases.tsv"          # empty corpus: 0 commands, must not crash
# 5 commands in total: 2 + 2 + 1 + 0

check() { # check TOOL LABEL : prints OK or the first violated property
python3 -I - "$1" "$tmp" <<'PY'
import json, subprocess, sys
tool, tmp = sys.argv[1:3]
p = subprocess.run([sys.executable, "-I", tool, tmp + "/guard.py", "--tests-dir", tmp + "/tests", "--repeats", "3", "--json"], capture_output=True, text=True)
if p.returncode != 0: print("tool rc=%d %s" % (p.returncode, p.stderr[-200:])); sys.exit(0)
try: d = json.loads(p.stdout)
except ValueError as e: print("not JSON: %s" % e); sys.exit(0)
c = d["corpora"]
want = {"commands.tsv": 2, "heldout-commands.tsv": 2, "recall-heldout.tsv": 1, "shell-diff-cases.tsv": 0, "ALL": 5}
for k, n in want.items():
    if c[k]["commands"] != n: print("%s: %d commands, want %d" % (k, c[k]["commands"], n)); sys.exit(0)
    if c[k]["n"] != n * 3: print("%s: %d samples, want %d" % (k, c[k]["n"], n * 3)); sys.exit(0)
for k in ("commands.tsv", "heldout-commands.tsv", "recall-heldout.tsv", "ALL"):
    v = c[k]
    if not (v["p50_ms"] <= v["p95_ms"] <= v["p99_ms"] <= v["max_ms"]): print("%s: percentiles not ordered" % k); sys.exit(0)
    if v["p50_ms"] < 1.5: print("%s: p50 %.3f ms below the 2 ms sleep the stub makes (timing not measured)" % (k, v["p50_ms"])); sys.exit(0)
if len(d["slowest"]) != 5: print("slowest: %d rows, want 5" % len(d["slowest"])); sys.exit(0)
if "cold" not in d or d["cold"]["rc"] != 0 or d["cold"]["wall_ms"] <= 0: print("cold run missing or failed"); sys.exit(0)
print("OK")
PY
}

r="$(check "$tool")"
[[ "$r" == OK ]] && ok "5-row corpus: counts, ordered percentiles, real per-sample timing, slowest list, cold run" || fail "tool on the 5-row corpus: $r"

# text report mode runs too
python3 -I "$tool" "$tmp/guard.py" --tests-dir "$tmp/tests" --repeats 2 --no-cold > "$tmp/txt" 2>&1; rc=$?
grep -q '^ALL ' "$tmp/txt" && grep -q '10 slowest' "$tmp/txt" && [[ $rc -eq 0 ]] && ok "text report has the ALL row and the slowest list" || fail "text report rc=$rc"

# mutations of a copy of the tool
sed 's/for _ in range(repeats):/for _ in range(0):/' "$tool" > "$tmp/m1.py"
cmp -s "$tool" "$tmp/m1.py" && fail "mutation 1 did not change the tool"
r="$(check "$tmp/m1.py")"; [[ "$r" != OK ]] && ok "mutation: timing loop runs no repeats -> RED ($r)" || fail "mutation 1 stayed green"
sed 's/dt = time.perf_counter_ns() - t0/dt = 0/' "$tool" > "$tmp/m2.py"
cmp -s "$tool" "$tmp/m2.py" && fail "mutation 2 did not change the tool"
r="$(check "$tmp/m2.py")"; [[ "$r" != OK ]] && ok "mutation: timing delta zeroed -> RED ($r)" || fail "mutation 2 stayed green"

printf '%d ok, %d failed\n' "$pass" "$bad"
[[ $bad -eq 0 ]]
