#!/usr/bin/env bash
# provenance: candidate; ttl: 2027-06-01; pinning: true
# ci-wall-trend-selftest.sh -- scripts/ci-wall-trend.py on SYNTHETIC gh JSON (--fixture, no network, no gh): the per-day columns
# (runs, green %, reruns, cancelled), the nearest-rank p90 and the median of the run wall and of the max selftest shard, the queue
# wait, the transient classification (5xx, 429, i/o timeout, oauth 403 from auth.docker.io, each only inside the error window of
# EVERY failed job; a plain 403, a 404 and a signature outside the window stay red_other), today is never written, and
# idempotence (a second run changes nothing). Three mutants of the script (idempotence dropped, every red transient, p90 = median)
# must each go RED on the same cases.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="${CI_WALL_TREND:-$here/../ci-wall-trend.py}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
n=0; fail=0
QUIET=0   # 1 while a mutant runs: its failures are the expected RED, not output to scan
check() { n=$((n+1)); if [[ "$2" != 0 ]]; then [[ "$QUIET" == 1 ]] || echo "FAIL: $1" >&2; fail=$((fail+1)); fi; }
eq() { [[ "$1" == "$2" ]]; check "$3 (got '$1', want '$2')" $?; }

python3 -I -B - "$T/fx.json" <<'PY'
import json, sys, datetime
def t(day, sec):  # day 'YYYY-MM-DD' + seconds -> iso
    d = datetime.datetime.fromisoformat(day + "T00:00:00") + datetime.timedelta(seconds=sec)
    return d.strftime("%Y-%m-%dT%H:%M:%SZ")
runs, jobs, logs = [], {}, {}
rid = [0]
def add(day, start, wall, concl, attempt=1, shard=None, failed=()):
    rid[0] += 1; i = rid[0]
    runs.append({"databaseId": i, "headSha": "s%d" % i, "createdAt": t(day, start), "updatedAt": t(day, start + wall),
                 "conclusion": concl, "attempt": attempt})
    js = [{"id": i * 100 + 1, "name": "selftests (shard 0)", "created_at": t(day, start), "started_at": t(day, start + 5),
           "completed_at": t(day, start + 5 + (shard or 10)), "conclusion": "failure" if 1 in failed else "success"},
          {"id": i * 100 + 2, "name": "selftests (shard 1)", "created_at": t(day, start), "started_at": t(day, start + 5),
           "completed_at": t(day, start + 5 + 3), "conclusion": "success"},
          {"id": i * 100 + 3, "name": "fast gates", "created_at": t(day, start), "started_at": t(day, start + 5),
           "completed_at": t(day, start + 20), "conclusion": "failure" if 3 in failed else "success"}]
    jobs[str(i)] = js
    return i
# day A: 10 green runs, wall 100..1000, shard max 10..100 -> wall med 550 p90 900, shard med 55 p90 90, queue 5
for k in range(1, 11):
    add("2026-12-10", k * 1000, k * 100, "success", shard=k * 10)
# day B: success, cancelled, one re-run success (attempt 2), three failures
add("2026-12-11", 0, 100, "success")
add("2026-12-11", 1000, 50, "cancelled")
add("2026-12-11", 2000, 100, "success", attempt=2)
pad = "\n".join("line %d" % k for k in range(40))
a = add("2026-12-11", 3000, 100, "failure", failed=(1,))   # transient: i/o timeout in the window
logs[str(a * 100 + 1)] = pad + "\nGet \"https://x\": dial tcp 1.2.3.4:443: i/o timeout\n##[error]Process completed with exit code 1.\n"
b = add("2026-12-11", 4000, 100, "failure", failed=(1,))   # other: assertion
logs[str(b * 100 + 1)] = pad + "\nFAIL case 3\n##[error]Process completed with exit code 1.\n"
c = add("2026-12-11", 5000, 100, "failure", failed=(1,))   # other: signature 40 lines before the error marker
logs[str(c * 100 + 1)] = "i/o timeout\n" + pad + "\n##[error]Process completed with exit code 1.\n"
# day C: every transient signature, then the near misses; a two-job failure needs BOTH transient
d1 = add("2026-12-12", 0, 100, "failure", failed=(1,)); logs[str(d1 * 100 + 1)] = "HTTP/2 503\n##[error]x\n"
d2 = add("2026-12-12", 1000, 100, "failure", failed=(1,)); logs[str(d2 * 100 + 1)] = "error: 429 Too Many Requests\n##[error]x\n"
d3 = add("2026-12-12", 2000, 100, "failure", failed=(1,)); logs[str(d3 * 100 + 1)] = "Head https://auth.docker.io/token: 403 Forbidden\n##[error]x\n"
d4 = add("2026-12-12", 3000, 100, "failure", failed=(1,)); logs[str(d4 * 100 + 1)] = "remote: 403 Forbidden\n##[error]x\n"
d5 = add("2026-12-12", 4000, 100, "failure", failed=(1,)); logs[str(d5 * 100 + 1)] = "not found 404\n##[error]x\n"
d6 = add("2026-12-12", 5000, 100, "failure", failed=(1, 3))
logs[str(d6 * 100 + 1)] = "i/o timeout\n##[error]x\n"; logs[str(d6 * 100 + 3)] = "FAIL gate\n##[error]x\n"   # one job not transient -> other
d7 = add("2026-12-12", 6000, 100, "failure", failed=(1,)); logs[str(d7 * 100 + 1)] = "i/o timeout\n"   # no error marker -> other
# today (2026-12-13): never written
add("2026-12-13", 0, 100, "success")
json.dump({"runs": runs, "jobs": jobs, "logs": logs}, open(sys.argv[1], "w"))
PY

suite() { # suite SCRIPT TAG -> sets F (failure count of this suite) and fills $T/$2/out.tsv
  local s="$1" d="$T/$2"; mkdir -p "$d"; rm -f "$d/out.tsv"
  local before=$fail
  python3 -I -B "$s" --fixture "$T/fx.json" --out "$d/out.tsv" --days 7 --today 2026-12-13 > "$d/p1.txt" 2>&1
  cp "$d/out.tsv" "$d/after1.tsv"
  python3 -I -B "$s" --fixture "$T/fx.json" --out "$d/out.tsv" --days 7 --today 2026-12-13 > "$d/p2.txt" 2>&1
  row() { awk -F'\t' -v k="$1" '$1 == k { print; exit }' "$d/out.tsv"; }
  # columns: day runs green green_pct reruns red_transient red_other cancelled wall_med wall_p90 shard_med shard_p90 queue_med
  eq "$(row 2026-12-10)" $'2026-12-10\t10\t10\t100.0\t0\t0\t0\t0\t550\t900\t55\t90\t5' "$2 day A: median, nearest-rank p90, shard max, queue"
  eq "$(row 2026-12-11)" $'2026-12-11\t6\t2\t33.3\t1\t1\t2\t1\t100\t100\t10\t10\t5' "$2 day B: green %, rerun, cancelled, one transient, two other"
  eq "$(row 2026-12-12)" $'2026-12-12\t7\t0\t0.0\t0\t3\t4\t0\t100\t100\t10\t10\t5' "$2 day C: 5xx/429/docker 403 transient; plain 403, 404, two-job, no marker other"
  eq "$(grep -c '^2026-12-13' "$d/out.tsv")" 0 "$2 today is never written"
  eq "$(grep -c '^2026-12-1[0-2]' "$d/out.tsv")" 3 "$2 idempotent: one row per day after two runs"
  cmp -s "$d/out.tsv" "$d/after1.tsv"; check "$2 idempotent: the second run changes nothing" $?
  eq "$(head -2 "$d/out.tsv" | tail -1 | cut -f1-3)" $'day\truns\tgreen' "$2 header row"
  LAST=$((fail - before))
}

suite "$SRC" real
eq "$LAST" 0 "the real script passes every case"
grep -q "2026-12-12" "$T/real/p1.txt"; check "the table is printed" $?

mutant() { # mutant TAG PYTHON-REPLACE-OLD NEW
  python3 -I -B - "$SRC" "$T/$1.py" "$2" "$3" <<'PY'
import sys
s = open(sys.argv[1]).read()
if sys.argv[3] not in s:
    sys.exit("mutation site missing: " + sys.argv[3])
open(sys.argv[2], "w").write(s.replace(sys.argv[3], sys.argv[4], 1))
PY
  check "mutant $1 applied" $?
  python3 -I -B -c 'import sys;compile(open(sys.argv[1]).read(),sys.argv[1],"exec")' "$T/$1.py" >/dev/null 2>&1; pg=$?
  check "mutant $1 parses (a syntax error is not a caught mutant)" "$pg"; [[ "$pg" == 0 ]] || return
  local keep=$fail
  QUIET=1; suite "$T/$1.py" "$1"; QUIET=0
  local got=$LAST
  fail=$keep   # the mutant's own failures are the expected RED, not this suite's
  if grep -qs Traceback "$T/$1/p1.txt" "$T/$1/p2.txt" || [[ ! -s "$T/$1/out.tsv" ]]; then check "mutant $1 crashed or wrote no table (a crash is not a rule break)" 1; return; fi
  [[ "$got" -gt 0 ]]; check "mutant $1 goes RED ($got case(s) failed)" $?
  if [[ "$got" -gt 0 ]]; then echo "MUTATION-RED: $1"; fi
}
mutant no-idempotence $'        if d in existing:\n            continue\n' $'        if False:\n            continue\n'
mutant all-transient 'return "transient" if all(' 'return "transient" if True or all('
mutant p90-is-median 'math.ceil(0.9 * len(s)) - 1' 'math.ceil(0.5 * len(s)) - 1'

echo "$n checks, $fail failed"
[[ "$fail" == 0 ]] && echo "$((n)) ok"
exit $((fail > 0))
