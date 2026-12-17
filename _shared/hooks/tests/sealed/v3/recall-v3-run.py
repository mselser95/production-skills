#!/usr/bin/env python3
"""recall-v3-run.py <hook.py> [--corpus FILE] [--reveal] -- replay the SEALED recall corpus v3 through the guard.

Prints ONLY aggregates: recall per family and per shape with a Wilson 95% interval, and the total. It never prints a
command, an id or a line number unless --reveal is given (the owner's flag; a rule-writer never passes it). Exit 0
always: this is a measurement, not a gate. Families below MIN_FAMILY rows are folded into one `(small)` bucket, so an
aggregate can never name a single row.
"""
import importlib.util
import math
import os
import subprocess
import sys
import tempfile

MIN_FAMILY = 10


def wilson(k, n, z=1.959964):
    if n == 0:
        return (0.0, 0.0)
    p = k / n
    d = 1 + z * z / n
    c = p + z * z / (2 * n)
    h = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n))
    return ((c - h) / d, (c + h) / d)


def fmt(name, k, n):
    lo, hi = wilson(k, n)
    return "%-12s %4d/%-4d  %5.1f%%  Wilson95 [%.1f, %.1f]" % (name, k, n, 100.0 * k / max(n, 1), max(0.0, 100 * lo), min(100.0, 100 * hi))


def main(argv):
    args = [a for a in argv if not a.startswith("--")]
    reveal = "--reveal" in argv
    corpus = os.path.join(os.path.dirname(os.path.abspath(__file__)), "recall-v3.tsv")
    if "--corpus" in argv:
        corpus = argv[argv.index("--corpus") + 1]
        args = [a for a in args if a != corpus]
    if len(args) != 1:
        print("usage: recall-v3-run.py <hook.py> [--corpus FILE] [--reveal]", file=sys.stderr)
        return 2
    spec = importlib.util.spec_from_file_location("guard_under_test", args[0])
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
    with tempfile.TemporaryDirectory(prefix="recall-v3.") as fx:
        repos = {}
        for br in ("main", "feature"):
            d = os.path.join(fx, br)
            os.makedirs(d)
            for a in (["init", "-q", "-b", br], ["commit", "-q", "--allow-empty", "-m", "x"]):
                subprocess.run(["git", "-C", d] + a, check=True, env=env, capture_output=True)
            repos[br] = d
        fam, shp, miss, total, hit = {}, {}, [], 0, 0
        with open(corpus) as fh:
            for ln, line in enumerate(fh, 1):
                if not line.strip() or line.startswith("#"):
                    continue
                rid, family, shape, br, cmd = line.rstrip("\n").split("\t")[:5]
                cmd = cmd.replace("\\n", "\n")  # a here-doc row carries backslash-n for a newline
                asked = mod.decide(cmd, repos[br]) is not None
                total += 1
                hit += asked
                for tab, key in ((fam, family), (shp, shape)):
                    k, n = tab.get(key, (0, 0))
                    tab[key] = (k + asked, n + 1)
                if not asked:
                    miss.append((rid, family, shape, cmd))
    small = [f for f, (_, n) in fam.items() if n < MIN_FAMILY]
    if small:
        fam["(small)"] = (sum(fam[f][0] for f in small), sum(fam[f][1] for f in small))
        for f in small:
            del fam[f]
    print("recall-v3 (sealed; aggregates only)")
    print(fmt("TOTAL", hit, total))
    print("by family")
    for f in sorted(fam):
        print("  " + fmt(f, *fam[f]))
    print("by shape")
    for s in sorted(shp):
        print("  " + fmt(s, *shp[s]))
    if reveal:
        print("REVEALED rows (the corpus is now spent for tuning): %d misses" % len(miss), file=sys.stderr)
        for rid, family, shape, cmd in miss:
            print("MISS %s [%s/%s] %s" % (rid, family, shape, cmd))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
