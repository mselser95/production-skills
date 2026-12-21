#!/usr/bin/env bash
# selftest-weights.sh -- rewrite benchmarks/selftest-weights.tsv, the weight table of `evidence-record.sh --shard-plan N`,
# from a run-once results file of a FULL `--run selftests` (one `selftest:<suite>` line per suite, `duration_ms` in column 5).
# One row per suite of the resolved list (`evidence-record.sh --list suites` order), seconds = duration rounded UP, at least 1.
# A suite with no line in the results file (or a line that is not well formed) is an error: nothing is written (exit 2).
# Weights are RELATIVE (they only order and balance the shards): a run with the default pool (2 CPUs, two suites at a time) is
# fine, and was the one used for the committed table; a sequential run (SELFTEST_JOBS=1) is more exact and takes ~15 minutes.
# Usage: scripts/selftest-weights.sh [--merge] <results.tsv> [run-id]   (run-id: only lines of that run; the LAST line of a suite wins)
# --merge: weigh only what the results file measured. A suite with a line is rewritten; a suite with no line KEEPS its row of
#   the existing table; a suite with neither is still an error (nothing written). Rows of suites no longer in the list are
#   dropped and named on stderr ("dropped (no longer in the list): ..."). Without the flag the behaviour is as described above (every suite needs a line).
#   A KEPT row may be STALE (the suite changed since it was weighed): stderr says "kept N / measured M / dropped D". A malformed row in the
#   existing table is an error (exit 2); duplicate rows: the last wins.
# Exit: 0 the table was written and every suite is within its time budget; 1 the table was written but
# scripts/time-budget-check.py --weights found a suite over its ceiling with no exception row (the rule broken);
# 2 on every other failure (usage, an unresolved list, a suite with no line, a malformed row), and nothing is written on a 2.
# provenance: candidate; ttl: 2027-03-03
set -uo pipefail
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/.." || exit 2
merge=0; if [[ "${1:-}" == "--merge" ]]; then merge=1; shift; fi
res="${1:-}"; run="${2:-}"
[[ -n "$res" && -f "$res" ]] || { echo "selftest-weights: usage: selftest-weights.sh [--merge] <results.tsv> [run-id]" >&2; exit 2; }
out=benchmarks/selftest-weights.tsv
old=/dev/null; [[ "$merge" == 1 && -f "$out" ]] && old="$out"
if [[ "$old" != /dev/null ]]; then # the existing table is read by the ONE rule of scripts/weights-validate.py (this awk block is byte-identical to evidence-record.sh's, pinned by selftest-weights-refresh-selftest.sh)
  LC_ALL=C awk -v wf="$old" '
    # weights-awk:begin (byte-identical in evidence-record.sh, prepush-guard.sh and land-lock.sh; the rule of scripts/weights-validate.py, pinned by selftest-weights-refresh-selftest.sh; run it under LC_ALL=C)
    function wrow(l,   f) { # 0 skipped, 1 a valid row (wsuite, wval), 2 refused: TAB and printable ASCII only (CR, NEL, U+2028, non-ASCII refused even in a comment), `suite<TAB>seconds`, 1 <= seconds <= 1e300
      if (l ~ /[^\t -~]/) return 2
      if (l ~ /^[ \t]*(#|$)/) return 0
      if (split(l, f, "\t") != 2 || f[1] == "" || f[2] !~ /^[0-9]+(\.[0-9]+)?$/ || f[2] + 0 < 1 || f[2] + 0 > 1e300) return 2
      wsuite = f[1]; wval = f[2] + 0; return 1
    }
    function wload(wf,   l, r, v, n) { # fills w[suite]; 0 ok, 2 refused (wbad says why, wline the row): a file with no row at all, or unreadable, is refused
      n = 0
      while ((r = (getline l < wf)) > 0) { v = wrow(l); if (v == 2) { wbad = "malformed row"; wline = l; close(wf); return 2 } if (v == 1) { n++; w[wsuite] = wval } }
      close(wf)
      if (r < 0) { wbad = "cannot read"; return 2 }
      if (n == 0) { wbad = "no weight row (an empty or comment-only file is refused)"; return 2 }
      return 0
    }
    # weights-awk:end
    BEGIN { if (wload(wf)) { print "selftest-weights: " wbad " in the existing table " wf (wline != "" ? ": " wline : "") " (same rule as scripts/weights-validate.py)" > "/dev/stderr"; exit 2 } }' || exit 2
fi
list=$(bash scripts/evidence-record.sh --list suites) || { echo "selftest-weights: the suite list does not resolve" >&2; exit 2; }
tmp=$(mktemp "${TMPDIR:-/tmp}/selftest-weights.XXXXXX") || exit 2
trap 'rm -f "$tmp"' EXIT
printf '%s\n' "$list" | awk -F'\t' -v rf="$res" -v run="$run" -v merge="$merge" -v of="$old" '
  BEGIN {
    while ((getline l < of) > 0) {
      if (l ~ /^[[:space:]]*(#|$)/) continue
      if (split(l, g, "\t") != 2 || g[1] == "" || g[2] !~ /^[0-9]+(\.[0-9]+)?$/) { print "selftest-weights: malformed row in the existing table: " l > "/dev/stderr"; exit 2 }
      if (!(g[1] in prev)) order[++np] = g[1]
      prev[g[1]] = g[2]
    }
    while ((getline l < rf) > 0) {
      n = split(l, f, "\t")
      if (n != 14 || f[1] != "v3" || f[2] !~ /^selftest:/ || f[5] !~ /^[0-9]+$/) continue
      if (run != "" && f[10] != run) continue
      ms[substr(f[2], 10)] = f[5] + 0
    }
    printf "# Seconds per selftest suite: the weight of `evidence-record.sh --shard-plan N` (LPT bin packing). `suite<TAB>seconds`.\n"
    if (merge) printf "# MERGED by scripts/selftest-weights.sh --merge: rows of measured suites rewritten, the others KEPT (a kept row may be stale); every suite of the list needs a row,\n"
    else printf "# GENERATED by scripts/selftest-weights.sh from a full `--run selftests` run; every suite of the list needs a row,\n"
    printf "# or the plan refuses. A row for a suite that no longer exists is ignored by the plan.\n"
  }
  {
    inlist[$0] = 1
    if (merge && !($0 in ms) && ($0 in prev)) { printf "%s\t%s\n", $0, prev[$0]; kept++; next }
    if (!($0 in ms)) { missing = missing " " $0; next }
    s = int((ms[$0] + 999) / 1000); if (s < 1) s = 1
    printf "%s\t%d\n", $0, s; measured++
  }
  END {
    if (missing != "") { print "selftest-weights: no usable selftest line for:" missing > "/dev/stderr"; exit 2 }
    for (i = 1; i <= np; i++) if (!(order[i] in inlist)) { d = d " " order[i]; nd++ }
    if (d != "") print "selftest-weights: dropped (no longer in the list):" d > "/dev/stderr"
    if (merge) printf "selftest-weights: kept %d / measured %d / dropped %d\n", kept, measured, nd > "/dev/stderr"
  }' > "$tmp" || exit 2
mkdir -p benchmarks && cat "$tmp" > "$out" || exit 2
echo "selftest-weights: wrote $out ($(awk '!/^#/' "$out" | awk 'END { print NR }') suites)"
# TIME BUDGET: a NEW row above the suite ceiling needs an exception row in benchmarks/time-budget.tsv (the gate `time-budget` checks
# the same thing on every run). The table is already written; the exit status says the budget needs a row (or a lower number).
if [[ -f scripts/time-budget-check.py && -f benchmarks/time-budget.tsv ]]; then
  python3 -I -B scripts/time-budget-check.py --weights "$out" || { echo "selftest-weights: the new weights break benchmarks/time-budget.tsv (add an exception row with a reason, or shrink the suite)" >&2; exit 1; }
fi
