#!/usr/bin/env python3
"""cpu-ratio.py -- per-suite cpu/wall ratios from the cpu.tsv sidecars of downloaded CI artifacts.

usage: python3 -I -B scripts/cpu-ratio.py DIR_OR_FILE...   (each DIR is searched recursively for cpu.tsv)

cpu.tsv line (written by scripts/run-once.sh, beside results.tsv, which stays 14 columns):
  v1 <id> <run> <epoch> <wall_ms> <user_ms> <sys_ms> <nproc> <jobs>
Prints one row per suite: id, runs, median wall s, median cpu s (user+sys), median cpu/wall. A ratio far below 1 means the suite
waits (I/O, sleeps, network), so CPU packing cannot help it; a ratio above 1 means it runs several threads or processes.
Malformed lines are counted and reported, never dropped silently.

runner.tsv (written once per shard job by scripts/runner-fingerprint.sh, beside cpu.tsv):
  v1 <shard> <run> <epoch> <cpu_model> <nproc> <image_version> <image_os> <cal_mib> <cal_ms>
When one sits beside a cpu.tsv it is joined per shard (the directory): a second table prints the shard's runner fingerprint, its
calibration ms (the runner-speed covariate) and the summed suite wall and cpu seconds of that shard. A cpu.tsv with no runner.tsv is
listed with "-" fields; a malformed runner line is counted and reported.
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


def runner_of(path):
    """(cpu_model, nproc, image, cal_mib, cal_ms, malformed) from the runner.tsv beside a cpu.tsv, or None when there is none."""
    rp = os.path.join(os.path.dirname(path), "runner.tsv")
    if not os.path.isfile(rp):
        return None
    got, bad = None, 0
    with open(rp, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            f = line.rstrip("\n").split("\t")
            if len(f) != 10 or f[0] != "v1" or not f[5].isdigit() or not f[8].isdigit() or not f[9].isdigit():
                bad += 1
                continue
            got = (f[4], f[5], (f[6] + "/" + f[7]), f[8], f[9])
    return (got + (bad,)) if got else (("-", "-", "-", "-", "-", bad))


def main(argv):
    if not argv:
        print(__doc__, file=sys.stderr)
        return 2
    rows, bad, shards, rbad = {}, 0, [], 0
    for p in files(argv):
        shard = {"dir": os.path.dirname(p) or ".", "runner": runner_of(p), "wall": 0, "cpu": 0}
        shards.append(shard)
        if shard["runner"]:
            rbad += shard["runner"][5]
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
                shard["wall"] += wall
                shard["cpu"] += cpu
    print("%-48s %5s %9s %9s %7s" % ("suite", "runs", "wall_s", "cpu_s", "ratio"))
    for sid in sorted(rows):
        w = statistics.median(x[0] for x in rows[sid])
        c = statistics.median(x[1] for x in rows[sid])
        print("%-48s %5d %9.1f %9.1f %7.2f" % (sid, len(rows[sid]), w / 1000, c / 1000, (c / w) if w else 0.0))
    if any(x["runner"] for x in shards):
        print("\n%-28s %-34s %5s %-22s %6s %9s %9s" % ("shard dir", "cpu model", "nproc", "image", "cal_ms", "wall_s", "cpu_s"))
        for x in sorted(shards, key=lambda x: x["dir"]):
            r = x["runner"] or ("-", "-", "-", "-", "-", 0)
            print("%-28s %-34s %5s %-22s %6s %9.1f %9.1f" % (x["dir"][-28:], r[0][:34], r[1], r[2][:22], r[4], x["wall"] / 1000, x["cpu"] / 1000))
    if bad or rbad:
        print("cpu-ratio: %d malformed line(s) skipped" % (bad + rbad), file=sys.stderr)
    return 0 if rows else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
