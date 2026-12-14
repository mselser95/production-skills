#!/usr/bin/env python3
"""suite-inputs-plan.py -- the data behind benchmarks/suite-inputs-shards.tsv.

  samples LOG...      print `suite<TAB>s1,s2,...` from CI job logs of the suite-inputs job (per-suite seconds = timestamp deltas between the
                      `ok <suite>` lines after `suite-inputs-ci: tracing`); the output is benchmarks/suite-inputs-samples.tsv
  plan N SAMPLES      print the plan (suite, shard, mean seconds) by longest-processing-time packing over N shards
  check PLAN SAMPLES  exit 1 unless every plan row has a samples row, its cost is within 2x of the samples' mean (a placeholder or a stale guess is
                      refused) and no samples row is missing from the plan; prints the offenders
provenance: candidate; ttl: 2027-06-30; pinning: false
"""
import datetime as D
import re
import sys


def samples(logs):
    out = {}
    for f in logs:
        prev = None
        for l in open(f, encoding="utf-8-sig"):
            m = re.match(r"(\S+)Z (.*)", l)
            if not m:
                continue
            ts = D.datetime.strptime(m.group(1)[:26], "%Y-%m-%dT%H:%M:%S.%f")
            if "suite-inputs-ci: tracing " in m.group(2):
                prev = ts
            mm = re.match(r"ok (\S+selftest\.sh)", m.group(2))
            if mm and prev:
                out.setdefault(mm.group(1), []).append(round((ts - prev).total_seconds(), 1))
                prev = ts
    return out


def read_samples(p):
    d = {}
    for l in open(p):
        if l.startswith("#") or not l.strip():
            continue
        s, v = l.rstrip("\n").split("\t")[:2]
        d[s] = [float(x) for x in v.split(",")]
    return d


def read_plan(p):
    d = {}
    for l in open(p):
        if l.startswith("#") or not l.strip():
            continue
        s, i, t = l.rstrip("\n").split("\t")[:3]
        d[s] = (int(i), float(t))
    return d


def mean(v):
    return sum(v) / len(v)


def main(a):
    if len(a) >= 2 and a[0] == "samples":
        for s, v in sorted(samples(a[1:]).items()):
            print("%s\t%s" % (s, ",".join("%.1f" % x for x in v)))
    elif len(a) == 3 and a[0] == "plan":
        n, sm = int(a[1]), read_samples(a[2])
        cost = {s: round(mean(v), 1) for s, v in sm.items()}
        bins = [0.0] * n
        for s in sorted(cost, key=lambda s: (-cost[s], s)):
            i = min(range(n), key=lambda i: (bins[i], i))
            bins[i] += cost[s]
            print("%s\t%d\t%.1f" % (s, i, cost[s]))
        print("shard sums: %s" % ", ".join("%.1f" % b for b in bins), file=sys.stderr)
    elif len(a) == 3 and a[0] == "check":
        plan, sm = read_plan(a[1]), read_samples(a[2])
        bad = []
        for s, (_, t) in sorted(plan.items()):
            if s not in sm:
                bad.append("%s: plan row without samples" % s)
                continue
            m = mean(sm[s])
            if t > 2 * m + 1 or t < m / 2 - 1:
                bad.append("%s: plan says %.1f s, the logs say %.1f s (%s)" % (s, t, m, ",".join("%.1f" % x for x in sm[s])))
        bad += ["%s: samples row not in the plan" % s for s in sorted(set(sm) - set(plan))]
        for b in bad:
            print("FAIL " + b)
        return 1 if bad else 0
    else:
        print(__doc__, file=sys.stderr)
        return 2
    return 0


sys.exit(main(sys.argv[1:]))
