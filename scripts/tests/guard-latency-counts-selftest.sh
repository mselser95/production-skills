#!/usr/bin/env bash
# guard-latency-counts-selftest.sh -- benchmarks/guard-latency/counts.py, the wall-clock-free latency ratchet (work
# counts: guard-file Python calls + regex calls per decide()). On a 6-row corpus and a stub guard: exact counts, the
# same count on a re-run, --record needs a --reason, --check passes on its own recording, fails on a RISE, and a copy
# of the guard with an injected QUADRATIC loop (a re-tokenize per word) goes RED while a host-load-style sleep does not
# move the count. Two mutations of a copy of the tool (profiling off; the worst row ignored) go RED too. No timing.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tool="$here/../../benchmarks/guard-latency/counts.py"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/guard-latency-counts-selftest.XXXXXX")"; trap 'rm -rf "$tmp"' EXIT
pass=0 bad=0
ok()   { pass=$((pass+1)); printf '  ok    %s\n' "$1"; }
fail() { bad=$((bad+1)); printf '  FAIL  %s\n' "$1"; }
[[ -f "$tool" ]] || { echo "guard-latency-counts selftest: missing $tool"; exit 1; }

mkdir -p "$tmp/tests"
cat > "$tmp/guard.py" <<'PY'
import re
_W = re.compile(r"\S+")
def _tok(c):
    return _W.findall(c)
def _word(w):
    return re.search("rm", w)
def decide(command, cwd=None):
    for w in _tok(command):
        _word(w)
    return None
PY
# the mutation: a quadratic loop (every word re-tokenizes the whole command and re-tests every word)
python3 -I - "$tmp/guard.py" "$tmp/quad.py" <<'PY'
import sys
s = open(sys.argv[1]).read()
s = s.replace("        _word(w)\n", "        _word(w)\n        for v in _tok(command):\n            _word(v)\n")
open(sys.argv[2], "w").write(s)
PY
cmp -s "$tmp/guard.py" "$tmp/quad.py" && fail "quadratic mutation did not change the guard"
sed 's/    for w in _tok(command):/    import time; time.sleep(0.05)\n    for w in _tok(command):/' "$tmp/guard.py" > "$tmp/slow.py"
printf '# c\nask\trm\tfeature\trm -rf /\nallow\tls\tfeature\tls\n' > "$tmp/tests/commands.tsv"
printf '# c\nallow\t-\ta:1\techo hi there\nask\t-\ta:2\tgit push\\nx y z\n' > "$tmp/tests/heldout-commands.tsv"
printf '# c\nask\tR1\trm\tlisted\tplain\tsrc\trm -rf ~ now please\n' > "$tmp/tests/recall-heldout.tsv"
: > "$tmp/tests/shell-diff-cases.tsv"
# Counts are read from the tool (exact numbers are not pinned: they follow the Python version's re internals); what is
# pinned is determinism, the worst row, and the RED/GREEN behaviour below.

run() { python3 -I "$1" "$tmp/${2:-guard.py}" --tests-dir "$tmp/tests" "${@:3}"; }

d1="$(run "$tool" guard.py --json 2>&1)"; d2="$(run "$tool" guard.py --json 2>&1)"
[[ -n "$d1" && "$d1" == "$d2" ]] && ok "two runs give the same counts" || fail "counts differ between runs: $d1 / $d2"
r="$(printf '%s' "$d1" | python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(d["rows"], d["total"], d["worst"])' 2>&1)"
read -r nrows total worst <<< "$r"
[[ "$nrows" == 5 && "$total" -gt 0 && "$worst" -gt 0 && "$worst" -le "$total" ]] && ok "5 rows, total $total, worst $worst" || fail "summary: $r"
printf '%s' "$d1" | python3 -I -c 'import json,sys; d=json.load(sys.stdin); sys.exit(0 if d["worst_command"].startswith("git push") or d["worst_command"].startswith("rm -rf ~") else 1)' \
  && ok "the worst row is a 5-word command" || fail "worst row: $d1"

# --record needs --reason; --record then --check round-trips
run "$tool" guard.py --record "$tmp/r.tsv" > "$tmp/o" 2>&1; rc=$?
[[ $rc -eq 2 && ! -f "$tmp/r.tsv" ]] && ok "--record without --reason refused (rc 2), nothing written" || fail "--record without reason rc=$rc"
run "$tool" guard.py --record "$tmp/r.tsv" --reason "selftest baseline" > "$tmp/o" 2>&1; rc=$?
[[ $rc -eq 0 ]] && grep -q '^# reason: selftest baseline' "$tmp/r.tsv" && ok "--record --reason writes the TSV with its reason" || fail "--record rc=$rc"
cols=$(awk -F'\t' '!/^#/ && NF>0 {print NF}' "$tmp/r.tsv" | tr '\n' ' ')
[[ $cols == '2 2 3 ' ]] && ok "TSV rows have 2/2/3 columns" || fail "TSV columns: $(awk -F'\t' '!/^#/{print NF}' "$tmp/r.tsv" | tr '\n' ' ')"
run "$tool" guard.py --check "$tmp/r.tsv" > "$tmp/o" 2>&1; rc=$?
[[ $rc -eq 0 ]] && ok "--check passes on its own recording" || fail "--check rc=$rc: $(tail -3 "$tmp/o")"
run "$tool" slow.py --check "$tmp/r.tsv" > "$tmp/o" 2>&1; rc=$?
[[ $rc -eq 0 ]] && ok "a 50 ms sleep per row (host-load style) does not move the count" || fail "sleep changed the count rc=$rc"

# the mutation: quadratic loop in a copy of the guard -> RED
run "$tool" quad.py --check "$tmp/r.tsv" > "$tmp/o" 2>&1; rc=$?
[[ $rc -eq 1 ]] && grep -q '^FAIL RISE total' "$tmp/o" && grep -q '^FAIL RISE worst' "$tmp/o" && ok "mutation: quadratic loop in the guard -> RED (RISE total + worst)" || fail "quadratic loop stayed green rc=$rc: $(tail -3 "$tmp/o")"
# a lowered count is STALE (the ratchet must be re-recorded)
run "$tool" quad.py --record "$tmp/q.tsv" --reason "quad baseline" > /dev/null 2>&1
run "$tool" guard.py --check "$tmp/q.tsv" > "$tmp/o" 2>&1; rc=$?
[[ $rc -eq 1 ]] && grep -q '^FAIL STALE total' "$tmp/o" && ok "a lowered count is STALE until re-recorded" || fail "stale not detected rc=$rc"

# mutations of a copy of the tool
sed 's/sys.setprofile(prof)$/pass/' "$tool" > "$tmp/m1.py"
cmp -s "$tool" "$tmp/m1.py" && fail "tool mutation 1 did not change the tool"
run "$tmp/m1.py" quad.py --check "$tmp/r.tsv" > "$tmp/o" 2>&1; rc=$?
[[ $rc -ne 0 ]] && ok "mutation: profiling off (counts 0) -> RED (rc $rc)" || fail "tool mutation 1 stayed green"
sed 's/if s\[k\] > want:/if False:/' "$tool" > "$tmp/m2.py"
cmp -s "$tool" "$tmp/m2.py" && fail "tool mutation 2 did not change the tool"
run "$tmp/m2.py" quad.py --check "$tmp/r.tsv" > "$tmp/o" 2>&1
grep -q 'RISE' "$tmp/o" && fail "tool mutation 2 still reports the rise" || ok "mutation: RISE comparison disabled -> the quadratic guard is no longer reported as a RISE"

printf '%d ok, %d failed\n' "$pass" "$bad"
[[ $bad -eq 0 ]]
