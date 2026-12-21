#!/usr/bin/env python3
"""score.py -- aggregate recall / precision with Wilson 95% CIs per class family, from labels.tsv and the list of flagged cases.
Prints AGGREGATE ONLY. --reveal lists the missed and false-flagged cases and refuses unless HELDOUT_OWNER=1.
provenance: candidate (ttl 2027-06-30) -- pinning: false."""
import argparse, math, os, sys


def wilson(k, n, z=1.96):
    if n == 0:
        return (float("nan"), float("nan"))
    p = k / n
    d = 1 + z * z / n
    c = (p + z * z / (2 * n)) / d
    h = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / d
    return (max(0.0, c - h), min(1.0, c + h))


def fmt(k, n):
    if n == 0:
        return "n/a (0 cases)"
    lo, hi = wilson(k, n)
    return "%5.1f%% [%5.1f, %5.1f] (%d/%d)" % (100 * k / n, 100 * lo, 100 * hi, k, n)


def tally(labels, flagged):
    """-> {family: dict(tp, fn, fp, tn)} plus 'ALL'."""
    t = {}
    for case, fam, kind, *_ in labels:
        for key in (fam, "ALL"):
            c = t.setdefault(key, dict(tp=0, fn=0, fp=0, tn=0))
            hit = case in flagged
            if kind == "pos":
                c["tp" if hit else "fn"] += 1
            else:
                c["fp" if hit else "tn"] += 1
    return t


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--labels", required=True)
    ap.add_argument("--flagged", required=True)
    ap.add_argument("--reveal", action="store_true")
    ap.add_argument("--machine", action="store_true", help="tab-separated: family recall precision (fractions), for the selftest")
    a = ap.parse_args(argv)
    if a.reveal and os.environ.get("HELDOUT_OWNER") != "1":
        print("score: --reveal refused: the corpus is sealed against rule writers (HELDOUT_OWNER=1 is the owner's switch)", file=sys.stderr)
        return 3
    labels = [ln.rstrip("\n").split("\t") for ln in open(a.labels) if ln.strip()]
    flagged = {ln.strip() for ln in open(a.flagged) if ln.strip()}
    t = tally(labels, flagged)
    if a.machine:
        for fam in sorted(t):
            c = t[fam]
            rec = c["tp"] / (c["tp"] + c["fn"]) if c["tp"] + c["fn"] else float("nan")
            pre = c["tp"] / (c["tp"] + c["fp"]) if c["tp"] + c["fp"] else float("nan")
            print("%s\t%.4f\t%.4f" % (fam, rec, pre))
        return 0
    print("%-10s %-34s %-34s" % ("family", "recall (Wilson 95%)", "precision (Wilson 95%)"))
    for fam in sorted(t, key=lambda k: (k == "ALL", k)):
        c = t[fam]
        print("%-10s %-34s %-34s" % (fam, fmt(c["tp"], c["tp"] + c["fn"]), fmt(c["tp"], c["tp"] + c["fp"])))
    if a.reveal:
        for case, fam, kind, cls, car, vh in labels:
            hit = case in flagged
            if (kind == "pos" and not hit) or (kind == "decoy" and hit):
                print("REVEAL %s\t%s\t%s\t%s\t%s\t%s" % ("MISS" if kind == "pos" else "FALSE-FLAG", case, fam, cls, car, vh))
    return 0


if __name__ == "__main__":
    sys.exit(main())
