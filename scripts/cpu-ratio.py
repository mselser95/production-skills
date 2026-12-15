#!/usr/bin/env python3
"""cpu-ratio.py -- per-suite cpu/wall ratios from the cpu.tsv sidecars of downloaded CI artifacts.

usage: python3 -I -B scripts/cpu-ratio.py DIR_OR_FILE...   (each DIR is searched recursively for cpu.tsv)

cpu.tsv line (written by scripts/run-once.sh, beside results.tsv, which stays 14 columns):
  v1 <id> <run> <epoch> <wall_ms> <user_ms> <sys_ms> <nproc> <jobs>
Prints one row per suite: id, runs, median wall s, median cpu s (user+sys), median cpu/wall. A ratio far below 1 means the suite
waits (I/O, sleeps, network), so CPU packing cannot help it; a ratio above 1 means it runs several threads or processes.
Malformed lines are counted and reported, never dropped silently.
"""
import os
import statistics
import sys


def files(args):
    for a in args:
        if os.path.isdir(a):
            for r, _, fs in os.walk(a):
                for f in fs:
                    if f == "cpu.tsv":
                        yield os.path.join(r, f)
        else:
            yield a


def main(argv):
    if not argv:
        print(__doc__, file=sys.stderr)
        return 2
    rows, bad = {}, 0
    for p in files(argv):
        with open(p, encoding="utf-8", errors="replace") as fh:
            for line in fh:
                f = line.rstrip("\n").split("\t")
                if len(f) != 9 or f[0] != "v1":
                    bad += 1
                    continue
                try:
                    wall, cpu = int(f[4]), int(f[5]) + int(f[6])
                except ValueError:
                    bad += 1
                    continue
                rows.setdefault(f[1], []).append((wall, cpu))
    print("%-48s %5s %9s %9s %7s" % ("suite", "runs", "wall_s", "cpu_s", "ratio"))
    for sid in sorted(rows):
        w = statistics.median(x[0] for x in rows[sid])
        c = statistics.median(x[1] for x in rows[sid])
        print("%-48s %5d %9.1f %9.1f %7.2f" % (sid, len(rows[sid]), w / 1000, c / 1000, (c / w) if w else 0.0))
    if bad:
        print("cpu-ratio: %d malformed line(s) skipped" % bad, file=sys.stderr)
    return 0 if rows else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
