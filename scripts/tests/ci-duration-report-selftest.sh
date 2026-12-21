#!/usr/bin/env bash
# ci-duration-report-selftest.sh -- proves scripts/ci-duration-report.py reports what the owner's "every CI job under 2
# minutes" rule needs, from a SYNTHETIC jobs fixture (no network; a fake `gh` on PATH serves it for the cache case).
# Cases: percentiles (nearest rank) for an even and an odd sample count; the flag threshold (p90 over the budget flags, p90
# exactly on it does not); the trend flag (last 10 vs previous 10, by median: a real rise flags, a rise under the noise floor and a job
# with fewer than 20 samples do not); failed jobs are not timed; cancelled runs are not counted; the critical path runs
# through `needs:` and weighs a matrix job as its slowest shard; empty input, and runs with no timed job, exit non-zero and
# never print an "ok"; a second invocation fetches no job list again (cache keyed by run id).
#
# Usage: ci-duration-report-selftest.sh [--mutations]
#   --mutations  apply ONE mutation at a time to a scratch COPY of the subject (the lines carrying `# MUT:<id>`) and
#                require the suite to go RED. Prints one RED/GREEN line each; exit 1 on any GREEN.
# Env:   CI_DURATION_SUBJECT  script under test (default ../ci-duration-report.py)
# Output: "gate-count: N" then "N ok, M failed". Exit 0 all ok, 1 any failure.
set -uo pipefail
case ${BASH_SOURCE[0]} in */*) here=$(cd "${BASH_SOURCE[0]%/*}" && pwd) ;; *) here=$(pwd) ;; esac
subject=${CI_DURATION_SUBJECT:-$here/../ci-duration-report.py}
SELF="$here/${BASH_SOURCE[0]##*/}"
[ -r "$subject" ] || { echo "no subject at $subject" >&2; exit 2; }

# default run: prove ONE mutation (the helper below, restricted by MUT_ONLY); MUT_INNER stops the mutated run recursing
if [ -z "${MUT_INNER:-}" ] && [ "${1:-}" != --mutations ]; then MUT_INNER=1 MUT_ONLY=budget bash "$SELF" --mutations || { echo "FAIL: default-run mutation budget not caught"; exit 1; }; fi
if [ "${1:-}" = --mutations ]; then
  W=$(mktemp -d "${TMPDIR:-/tmp}/cidur-mut.XXXXXX"); trap 'rm -rf "$W"' EXIT
  green=0; red=0
  for m in pct trend budget critical success empty nocache complete suffix watch since green; do
    [ -n "${MUT_ONLY:-}" ] && [ "$m" != "$MUT_ONLY" ] && continue
    case $m in
      pct) rep='k = max(1, math.ceil(q * n) - 1)' ;;
      trend) rep='up = rm > pm' ;;
      budget) rep='"over": p90 >= budget,' ;;
      critical) rep='if cand[0] < tail[0]:' ;;
      success) rep='if not job.get("started_at") or not job.get("completed_at"):' ;;
      empty) rep='return 0' ;;
      nocache) rep='if False:' ;;
      suffix) rep='suffix = r"(?: X)?"' ;;
      watch) rep='shown = [r for r in rows if r["over"] or r["up"]] if flagged_only else rows' ;;
      since) rep='runs = [r for r in runs if r["id"] >= 0]' ;;
      green) rep='runs = [r for r in runs if True]' ;;
      complete) rep='full = [c for c, complete in cps]' ;;
    esac
    sed "/MUT:$m/s/^\\( *\\).*\$/\\1$rep # mutated/" "$subject" >"$W/s.py"
    cmp -s "$subject" "$W/s.py" && { echo "UNAPPLIED $m"; green=$((green + 1)); continue; }
    out=$(CI_DURATION_SUBJECT="$W/s.py" bash "$SELF" 2>&1); rc=$?
    if [ "$rc" -ne 0 ]; then red=$((red + 1)); echo "RED   $m: $(printf '%s\n' "$out" | grep -m1 '^FAIL')"
    echo "MUTATION-RED: $m"
    else green=$((green + 1)); echo "GREEN $m (the suite did not notice)"; fi
  done
  echo "$red RED, $green not RED"
  [ "$green" -eq 0 ]; exit $?
fi

T=$(mktemp -d "${TMPDIR:-/tmp}/cidur-st.XXXXXX"); trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "ok:   $1"; }
bad()  { fail=$((fail + 1)); echo "FAIL: $1"; }
[ -n "${MUT_INNER:-}" ] && bad() { echo "FAIL: $1"; exit 1; } # default-run mutation: stop at the first case that kills it, do not run the whole suite
eq()   { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }
has()  { if [ -n "$(printf '%s\n' "$2" | grep -E -- "$3" || true)" ]; then ok "$1"; else bad "$1 (no line matches /$3/)"; fi; }
hasnt() { if [ -n "$(printf '%s\n' "$2" | grep -E -- "$3" || true)" ]; then bad "$1 (a line matches /$3/)"; else ok "$1"; fi; }
command -v python3 >/dev/null || { echo "python3 missing" >&2; exit 2; }

# the graph: a -> b, a -> m (matrix), b+m -> c; d alone (a matrix with no name: template)
cat >"$T/wf.yaml" <<'Y'
name: T
jobs:
  a:
    runs-on: x
  b:
    needs: a
  m:
    name: m (shard ${{ matrix.shard }})
    needs: [a]
  c:
    needs: [b, m]
  d:
    runs-on: x
Y

# fixture: 20 completed master runs (oldest first) + one cancelled; per run the jobs and their seconds
mkdir -p "$T/fx"
python3 -I - "$T/fx" <<'PY'
import json, sys
from datetime import datetime, timedelta, timezone
d = sys.argv[1]
base = datetime(2026, 12, 1, tzinfo=timezone.utc)
def job(name, secs, concl="success"):
    s = base
    return {"name": name, "conclusion": concl,
            "started_at": s.strftime("%Y-%m-%dT%H:%M:%SZ"),
            "completed_at": (s + timedelta(seconds=secs)).strftime("%Y-%m-%dT%H:%M:%SZ")}
runs = []
for i in range(20):
    rid = 1000 + i
    a = 10 * (i % 10 + 1)
    jobs = [job("a", a), job("b", 30), job("m (shard 1)", 20), job("m (shard 2)", 50), job("c", 5),
            job("slow", 130), job("edge", 120), job("up", 20 if i < 10 else 40), job("tiny", 2 if i < 10 else 3),
            job("failing", 999, "failure"), job("skipped", 0, "skipped")]
    jobs.append(job("d (x)", 12))
    jobs.append(job("db (timescale)", 50))
    if i >= 15:
        jobs.append(job("young", [10, 20, 40, 70, 100][i - 15]))
    json.dump(jobs, open("%s/jobs-%d.json" % (d, rid), "w"))
    runs.append({"id": rid, "status": "completed", "conclusion": "success" if i % 2 else "failure",
                 "created_at": (base + timedelta(hours=i)).strftime("%Y-%m-%dT%H:%M:%SZ")})
runs.append({"id": 2000, "status": "completed", "conclusion": "cancelled", "created_at": "2026-12-30T00:00:00Z"})
# a newer run that lost most of its jobs (an upstream failure): it must not shorten the critical path
runs.append({"id": 3000, "status": "completed", "conclusion": "failure", "created_at": "2026-12-29T00:00:00Z"})
json.dump([job("c", 7)], open("%s/jobs-3000.json" % d, "w"))
json.dump([{"name": "cancelled-only", "conclusion": "success"}], open("%s/jobs-2000.json" % d, "w"))
json.dump({"workflow_runs": runs}, open("%s/runs.json" % d, "w"))
PY

run() { python3 -I -B "$subject" --from-dir "$T/fx" --graph "$T/wf.yaml" "$@" 2>&1; }
out=$(run -n 40); rc=$?
eq "report exits 0" "$rc" 0
has "even sample count: p50 50, p90 90, max 100 (nearest rank)" "$out" '^a +20 +50 +90 +100 *$'
has "odd sample count (5): p50 40, p90 100" "$out" '^young +5 +40 +100 +100 *$'
has "p90 130 over the 120 s budget is flagged" "$out" '^slow .*OVER-BUDGET'
hasnt "p90 exactly on the budget is not flagged" "$out" '^edge .*OVER-BUDGET'
hasnt "a fast job carries no flag" "$out" '^b +20 .*(OVER|TREND)'
has "a real rise (20 s -> 40 s) is flagged as a trend" "$out" '^up .*TREND-UP\(20s->40s\)'
hasnt "a rise under the noise floor (2 s -> 3 s) is not" "$out" '^tiny .*TREND'
hasnt "fewer than 20 samples never flags a trend" "$out" '^young .*TREND'
hasnt "a failed job is not timed" "$out" '^failing '
hasnt "a skipped job is not timed" "$out" '^skipped '
hasnt "a cancelled run is not counted" "$out" 'cancelled-only'
has "the slowest job heads the table" "$(printf '%s\n' "$out" | sed -n 6p)" '^slow '
has "critical path goes a -> m -> c through the slower matrix shard, 155 s in the latest run" "$out" 'a -> m -> c'
has "latest run's chain length" "$out" 'chain \(155s\)'
has "critical path p50 across runs (a is 10..100 twice, +55)" "$out" 'critical path over 20 complete runs: p50 105s'
has "the collapsed table counts a matrix as its slowest shard per run (m: 50 s)" "$out" '^m +20 +50 +50 +50 *$'
has "flagged-only prints the flagged names and not the fast ones" "$(run -n 40 --flagged-only)" '^slow '
hasnt "flagged-only drops the fast names" "$(run -n 40 --flagged-only | sed '/PER WORKFLOW JOB/,$d')" '^b '
has "flagged-only also lists a watched name that is under budget (--watch edge)" "$(run -n 40 --flagged-only --watch edge | sed '/PER WORKFLOW JOB/,$d')" '^edge '
hasnt "and without the watch it stays out" "$(run -n 40 --flagged-only --watch zzz | sed '/PER WORKFLOW JOB/,$d')" '^edge '
has "the default watch lists db (timescale) while under budget" "$(run -n 40 --flagged-only | sed '/PER WORKFLOW JOB/,$d')" '^db \(timescale\) +20 +50 '
hasnt "and the full-table-less flagged view of a non-watched fast name stays out" "$(run -n 40 --flagged-only | sed '/PER WORKFLOW JOB/,$d')" '^tiny '
has "--since-run 1015 --green-only keeps the 3 green runs from id 1015 on (1015, 1017, 1019)" "$(run -n 40 --since-run 1015 --green-only)" '^pr.yaml on master: 3 runs with timings'
has "--since-run alone keeps the failed ones too (1015..1019 and the lost-jobs run 3000 = 6)" "$(run -n 40 --since-run 1015)" '^pr.yaml on master: 6 runs with timings'
has "the cut is on the run id: since 1019 keeps 1019 and 3000 only" "$(run -n 40 --since-run 1019)" '^pr.yaml on master: 2 runs with timings'
has "a matrix job with no name template (\"d (x)\") maps to its key" "$out" '^d +20 +12 +12 +12 *$'
has "flagged count" "$out" '^flagged jobs: 2$'
run -n 40 --strict >/dev/null; eq "--strict exits 3 when a job is flagged" "$?" 3
run -n 40 --budget 1000 --strict >/dev/null; rc=$?
# with a huge budget only the trend remains: still flagged
eq "--strict still exits 3 for a trend alone" "$rc" 3
run -n 3 >/dev/null; eq "-n limits the runs" "$?" 0
out=$(run -n 3); has "-n 3 reads 3 runs" "$out" '3 runs with timings'

# empty input: no runs, then runs without a timed job -> exit 2, never an ok
mkdir -p "$T/empty"; echo '{"workflow_runs": []}' >"$T/empty/runs.json"
out=$(python3 -I -B "$subject" --from-dir "$T/empty" --graph "$T/wf.yaml" 2>&1); rc=$?
eq "no runs exits 2" "$rc" 2
hasnt "no runs prints no report and no ok" "$out" '(^job |[Oo]k\b|flagged jobs)'
mkdir -p "$T/notime"
echo '{"workflow_runs": [{"id": 1, "status": "completed", "conclusion": "success", "created_at": "2026-12-01T00:00:00Z"}]}' >"$T/notime/runs.json"
echo '[{"name": "a", "conclusion": "skipped", "started_at": null, "completed_at": null}]' >"$T/notime/jobs-1.json"
out=$(python3 -I -B "$subject" --from-dir "$T/notime" --graph "$T/wf.yaml" 2>&1); rc=$?
eq "runs with no timed job exit 2" "$rc" 2
hasnt "and print no ok" "$out" '(^job |[Oo]k\b|flagged jobs)'
python3 -I -B "$subject" --bogus >/dev/null 2>&1; eq "bad usage exits 64" "$?" 64

# cache: a fake gh serves the run list and the job lists and counts calls; the second invocation makes none for jobs
mkdir -p "$T/bin"
cat >"$T/bin/gh" <<'G'
#!/usr/bin/env bash
echo "$2" >>"$FAKE_GH_LOG"
case $2 in
  *workflows/*/runs*) cat "$FAKE_FX/runs.json" ;;
  *actions/runs/*/jobs*) id=${2#*actions/runs/}; id=${id%%/*}; python3 -I -c 'import json,sys; j=json.load(open(sys.argv[1])); print(json.dumps({"total_count": len(j), "jobs": j}))' "$FAKE_FX/jobs-$id.json" ;;
  *) exit 1 ;;
esac
G
chmod +x "$T/bin/gh"
export FAKE_GH_LOG="$T/gh.log" FAKE_FX="$T/fx" CI_STATUS_REPO=o/r CI_DURATIONS_CACHE="$T/cache"
: >"$FAKE_GH_LOG"
out=$(PATH="$T/bin:$PATH" python3 -I -B "$subject" --graph "$T/wf.yaml" -n 40 2>&1); rc=$?
eq "live path with the fake gh exits 0" "$rc" 0
first=$(grep -c '/jobs' "$FAKE_GH_LOG")
eq "first run fetches one job list per run (22 runs, one cancelled and not fetched = 21)" "$first" 21
PATH="$T/bin:$PATH" python3 -I -B "$subject" --graph "$T/wf.yaml" -n 40 >/dev/null 2>&1
eq "second run fetches no job list again" "$(grep -c '/jobs' "$FAKE_GH_LOG")" "$first"
eq "and the run list is cached too (one call in all)" "$(grep -c 'workflows/' "$FAKE_GH_LOG")" 1

echo "gate-count: $pass"
echo "$pass ok, $fail failed"  # LAST: the pre-push summary check and the trend gate read the final line
[ "$fail" -eq 0 ]
