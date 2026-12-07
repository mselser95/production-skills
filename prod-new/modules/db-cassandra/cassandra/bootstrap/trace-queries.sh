#!/bin/bash
# trace-queries.sh - live proof, per hot query in /queries: run it as app_ro with its declared consistency and TRACING ON and
# require a single-partition read (never a range / seq scan) and the declared consistency in system_traces.sessions.
set -u
# shellcheck source=/dev/null
. /bootstrap/lib.sh
cq_prep app_ro; cq_prep admin
bad=0
for f in /queries/*.cql; do
  n=$(basename "$f" .cql)
  python3 -I - "$f" > "/tmp/q.$n.cql" <<'PY'
import re, sys
t = open(sys.argv[1]).read()
cl = re.search(r"^--\s*consistency:\s*(\S+)", t, re.M).group(1)
binds = [b for b in re.split(r",\s*(?=(?:[^']*'[^']*')*[^']*$)", re.search(r"^--\s*bind:\s*(.*)$", t, re.M).group(1)) if b.strip()]
body = "\n".join(l for l in t.splitlines() if not l.startswith("--"))
for b in binds: body = body.replace("?", b.strip(), 1)
print("CONSISTENCY %s;\nTRACING ON;\n%s" % (cl, body))
PY
  out=$(cq app_ro -f "/tmp/q.$n.cql" 2>&1); rc=$?
  sid=$(grep -oE 'Tracing session: [0-9a-f-]{36}' <<<"$out" | awk '{print $3}' | head -1)
  want=$(grep -m1 -oE '^CONSISTENCY [A-Z_]+' "/tmp/q.$n.cql" | awk '{print $2}')
  if [ "$rc" != 0 ] || [ -z "$sid" ]; then echo "TRACE FAIL $n: query or trace failed: $(tr '\n' ' ' <<<"$out" | cut -c1-200)"; bad=1; continue; fi
  if grep -qiE 'seq scan|range slice|Executing range|ReadCommand.*PartitionRange' <<<"$out"; then echo "TRACE FAIL $n: a range / full scan appears in the trace"; bad=1; continue; fi
  if ! grep -qE 'Executing single-partition query on|using index' <<<"$out"; then echo "TRACE FAIL $n: no single-partition read in the trace"; bad=1; continue; fi
  got=$(cq_val admin "SELECT parameters FROM system_traces.sessions WHERE session_id = $sid" ; cq admin -e "SELECT parameters FROM system_traces.sessions WHERE session_id = $sid" | tr -d '\n')
  if ! grep -qE "consistency_level.{0,6}$want" <<<"$got"; then echo "TRACE FAIL $n: consistency in the trace is not $want: $(cut -c1-200 <<<"$got")"; bad=1; continue; fi
  echo "TRACE ok $n (single partition, $want)"
done
exit $bad
