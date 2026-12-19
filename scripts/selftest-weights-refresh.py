#!/usr/bin/env python3
"""selftest-weights-refresh.py -- propose a new benchmarks/selftest-weights.tsv from CI job logs (p380). It NEVER writes the registry.

The input is the per-suite lines the selftest pool prints in CI (scripts/evidence-record.sh, pool_emit):

    <suite> ok <secs>s cold        a suite that ran
    <suite> cached <secs>s cached  a suite the gate cache served (its seconds say nothing about the suite: EXCLUDED)
    <suite> FAIL <secs>s cold      a failed run (EXCLUDED: a failure's wall is not the suite's weight)
    <suite> ok ?s cold             a run whose timing file was not written (SKIPPED, counted per suite: never a 0 s sample; a suite with only
                                   such lines has no measurement)

in any number of log files (`gh run view <id> --log > file`, or a plain shard log: a leading timestamp or `job<TAB>step<TAB>`
column is ignored). The weight proposed for a suite is the MEDIAN of its COLD ok seconds over every line seen, rounded half up
and floored at 1 s (MIN_WEIGHT); a cold sample over 600 s (MAX_SAMPLE) is rejected and counted (`rejected` line); a registry row under 1 s is refused (exit 2).

Usage:
  selftest-weights-refresh.py [--weights FILE] [--suites FILE] [--shards N] [--stale PCT] LOG...
      prints the proposed TSV, then a diff: `stale` (a row off by more than PCT %, default 30), `missing` (a suite with no row),
      `orphan` (a row of a suite that is no longer in the list). Exit 0.
  selftest-weights-refresh.py --check [--budget S] [LOG...]
      exit 1 when a suite has no row (in the registry, or measured in the logs given), or when the heaviest shard of a plain LPT
      packing over N shards (default 32) is predicted over S seconds (default 120). With logs, measured medians replace the rows.
  --weights FILE  default benchmarks/selftest-weights.tsv     --suites FILE  one suite per line; default `bash scripts/evidence-record.sh --list suites`
Exit 2: unreadable input or no suite list (nothing checked: never a pass).
"""
import argparse
import re
import statistics
import importlib.util
import os
import subprocess
import sys

_spec = importlib.util.spec_from_file_location("weights_validate", os.path.join(os.path.dirname(os.path.abspath(__file__)), "weights-validate.py"))
_wv = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_wv)

# A suite never costs less than 1 s: the pool times in whole seconds (SECONDS truncates), so a sub-second suite records 0s; a weight of 0 would make
# the LPT packing treat it as free. Proposed weights are floored at MIN_WEIGHT and read_weights refuses a row below it.
MIN_WEIGHT = 1
# A sample above this is rejected, not a measurement: 600 s is more than 6x the heaviest current weight (93 s) and a suite over it is a hang or a
# mis-parse (a runner stall), which must not become a weight. Counted per suite, printed as `rejected`.
MAX_SAMPLE = 600

LINE = re.compile(r"(?:^|\s)(\S+\.\S+)\s+(ok|cached|FAIL)\s+(\d+|\?)s\s+(cold|cached)\s*$")


def read_weights(path):
    return _wv.load_weights(path)  # the shared validation (scripts/weights-validate.py): malformed, non-finite and < 1 s rows are refused


def read_suites(path):
    if path:
        with open(path, encoding="utf-8") as f:
            return [x.strip() for x in f if x.strip() and not x.lstrip().startswith("#")]
    out = subprocess.run(["bash", "scripts/evidence-record.sh", "--list", "suites"], capture_output=True, text=True)
    if out.returncode != 0:
        raise ValueError("the suite list does not resolve (--suites FILE names one)")
    return [x.strip() for x in out.stdout.splitlines() if x.strip()]


def cold_medians(logs):
    """(suite -> (median cold seconds, number of cold samples), suite -> number of `?s` lines skipped); cached and FAIL lines are not samples."""
    samples = {}
    skipped = {}
    rejected = {}
    for p in logs:
        with open(p, encoding="utf-8", errors="replace") as f:
            for raw in f:
                m = LINE.search(raw.rstrip("\n"))
                if not m:
                    continue
                suite, kind, secs, mark = m.group(1), m.group(2), m.group(3), m.group(4)
                if secs == "?":
                    if kind == "ok":
                        skipped[suite] = skipped.get(suite, 0) + 1
                    continue
                if kind == "ok" and mark == "cold":
                    if int(secs) > MAX_SAMPLE:
                        rejected[suite] = rejected.get(suite, 0) + 1
                        continue
                    samples.setdefault(suite, []).append(int(secs))
    return {s: (max(MIN_WEIGHT, int(statistics.median(v) + 0.5)), len(v)) for s, v in samples.items()}, skipped, rejected


def fmt(x):
    return str(int(x)) if float(x).is_integer() else repr(x)


def predict_max_shard(weights, suites, n):
    """plain LPT: heaviest first (then by path), each into the lightest bin (lowest index on a tie); the heaviest bin's sum."""
    bins = [0.0] * n
    for s in sorted(suites, key=lambda s: (-weights.get(s, 0.0), s)):
        i = min(range(n), key=lambda j: (bins[j], j))
        bins[i] += weights.get(s, 0.0)
    return max(bins) if bins else 0.0


def main(argv):
    ap = argparse.ArgumentParser(add_help=True)
    ap.add_argument("logs", nargs="*")
    ap.add_argument("--weights", default="benchmarks/selftest-weights.tsv")
    ap.add_argument("--suites")
    ap.add_argument("--shards", type=int, default=32)
    ap.add_argument("--stale", type=float, default=30.0)
    ap.add_argument("--budget", type=float, default=120.0)
    ap.add_argument("--check", action="store_true")
    a = ap.parse_args(argv)
    if a.shards < 1:
        print("selftest-weights-refresh: --shards must be a positive integer", file=sys.stderr)
        return 2
    try:
        old = read_weights(a.weights)
        suites = read_suites(a.suites)
        med, skipped, rejected = cold_medians(a.logs)
    except (OSError, ValueError) as e:
        print("selftest-weights-refresh: " + str(e), file=sys.stderr)
        return 2
    if not suites:
        print("selftest-weights-refresh: the suite list is empty (nothing checked)", file=sys.stderr)
        return 2
    listed = set(suites)
    new = {}
    for s in sorted(listed):
        if s in med:
            new[s] = float(med[s][0])
        elif s in old:
            new[s] = old[s]
    missing = sorted(s for s in listed if s not in new)  # no row and no measurement: --check refuses
    norow = sorted(s for s in listed if s not in old)  # no row in the registry (a measurement may propose one)
    orphan = sorted(s for s in old if s not in listed)
    stale = sorted(s for s in listed if s in med and s in old and old[s] > 0 and abs(med[s][0] - old[s]) / old[s] * 100.0 > a.stale)
    over = [s for s in listed if rejected.get(s) and s not in med]  # rejected samples and no accepted one
    if a.check:
        bad = 0
        for s in missing:
            print("CHECK missing\t" + s + "\tno weight row and no cold measurement")
            bad = 1
        top = predict_max_shard(new, listed, a.shards)
        if top > a.budget:
            print("CHECK shard\tthe heaviest of %d shards is predicted %.0f s, over %.0f s" % (a.shards, top, a.budget))
            bad = 1
        for s in sorted(over):
            print("CHECK %s all samples over ceiling\t%d samples over %d s, none accepted: the suite breaks the 2-minute rule and its weight would stay stale" % (s, rejected[s], MAX_SAMPLE))
            bad = 1
        if not bad:
            print("ok: %d suites all weighed, heaviest of %d shards predicted %.0f s (budget %.0f s)" % (len(listed), a.shards, top, a.budget))
        return bad
    print("## proposed (%d suites, %d measured cold)" % (len(new), len(med)))
    for s in sorted(new):
        print(s + "\t" + fmt(new[s]))
    print("## diff")
    for s in stale:
        print("stale\t%s\t%s\t%s\t%d samples" % (s, fmt(old[s]), fmt(new[s]), med[s][1]))
    for s in norow:
        print("missing\t" + s + "\t-\t" + (fmt(new[s]) if s in new else "-"))
    for s in orphan:
        print("orphan\t%s\t%s\t-" % (s, fmt(old[s])))
    for s in sorted(skipped):
        print("skipped\t%s\t%d unmeasured (?s) lines%s" % (s, skipped[s], "" if s in med else ", no measurement"))
    for s in sorted(rejected):
        print("rejected\t%s\t%d samples over %d s" % (s, rejected[s], MAX_SAMPLE))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
