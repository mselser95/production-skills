#!/usr/bin/env python3
"""guard-latency-ratchet.py -- a ratchet on the cold start of _shared/hooks/destructive-guard.py (it runs on every Bash call).

Timing: median of N cold runs of `python3 -I <guard>` on one fixed stdin, divided by the median of N `python3 -I -c pass` runs taken
in the same session (interleaved, so host drift hits both). The RATIO is recorded, never absolute ms. ADVISORY by default (a loaded host
flakes it: 4.8..14.9 over 5 runs): over baseline * 1.25 it prints the ratio and a WARN line and exits 0; it FAILS only with --strict-timing
(manual, on a quiet host).
Static proxy (no timing, deterministic on CI, the BLOCKING gate): guard source bytes and its count of `re.compile` calls; FAIL when either
exceeds its baseline by more than 10 %.
Baseline: benchmarks/guard-latency-baseline.tsv (`metric<TAB>value`: ratio, bytes, recompiles). A bigger budget is a reviewed hand
edit of that file; `--update` may only LOWER a metric (refuses, rc 1, when nothing is lower or any metric is higher).
Usage: guard-latency-ratchet.py [--root R] [--baseline F] [--runs N] [--static-only] [--strict-timing] [--update] [--ratio X]  (--ratio injects the
current ratio, for the selftest). Exit: 0 ok - 1 over budget / refused update - 2 cannot run. Budget: ~2 s.
"""
import argparse, os, re, statistics, subprocess, sys, time

TIME_TOL = 1.25    # ratio may exceed baseline by 25 %
STATIC_TOL = 1.10  # size / compile count may exceed baseline by 10 %
STDIN = b'{"tool_name":"Bash","tool_input":{"command":"ls -la"}}'
METRICS = ("ratio", "bytes", "recompiles")


def static_numbers(guard):
    src = open(guard, "rb").read()
    n = len(re.findall(rb"\bre\.compile\(", src))
    return {"bytes": float(len(src)), "recompiles": float(n)}


def run_once(argv, data):
    t = time.perf_counter()
    subprocess.run(argv, input=data, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
    return time.perf_counter() - t


def measure_ratio(guard, runs):
    py = sys.executable or "python3"
    g, f = [], []
    run_once([py, "-I", "-c", "pass"], b"")  # warm the page cache for the interpreter
    for _ in range(runs):
        f.append(run_once([py, "-I", "-c", "pass"], b""))
        g.append(run_once([py, "-I", guard], STDIN))
    return statistics.median(g) / statistics.median(f)


def read_baseline(path):
    d = {}
    for line in open(path):
        if line.startswith("#") or not line.strip():
            continue
        k, _, v = line.rstrip("\n").partition("\t")
        if k == "metric":
            continue
        d[k] = float(v)
    miss = [m for m in METRICS if m not in d]
    if miss:
        raise ValueError("baseline lacks " + ",".join(miss))
    return d


def write_baseline(path, d):
    with open(path, "w") as fh:
        fh.write("# Ratchet baseline for scripts/guard-latency-ratchet.py. ratio = median cold start of the guard / median `python3 -I -c pass`.\n")
        fh.write("# `--update` may only LOWER a value; raising one is a reviewed hand edit.\n")
        fh.write("metric\tvalue\n")
        for m in METRICS:
            fh.write("%s\t%s\n" % (m, ("%.3f" % d[m]) if m == "ratio" else "%d" % d[m]))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
    ap.add_argument("--baseline")
    ap.add_argument("--guard")
    ap.add_argument("--runs", type=int, default=9)
    ap.add_argument("--static-only", action="store_true")
    ap.add_argument("--strict-timing", action="store_true")
    ap.add_argument("--update", action="store_true")
    ap.add_argument("--ratio", type=float)
    a = ap.parse_args()
    base_path = a.baseline or os.path.join(a.root, "benchmarks", "guard-latency-baseline.tsv")
    guard = a.guard or os.path.join(a.root, "_shared", "hooks", "destructive-guard.py")
    try:
        base = read_baseline(base_path)
        cur = static_numbers(guard)
        if a.ratio is not None:
            cur["ratio"] = a.ratio
        elif not a.static_only:
            cur["ratio"] = measure_ratio(guard, a.runs)
    except (OSError, ValueError) as e:
        print("guard-latency: cannot run: %s" % e)
        return 2
    bad = []
    if "ratio" in cur and cur["ratio"] > base["ratio"] * TIME_TOL:
        msg = "ratio %.3f > baseline %.3f * %.2f" % (cur["ratio"], base["ratio"], TIME_TOL)
        if a.strict_timing:
            bad.append(msg)
        else:
            print("WARN guard-latency (advisory, not a gate; --strict-timing fails on it): " + msg)
    for m in ("bytes", "recompiles"):
        if cur[m] > base[m] * STATIC_TOL:
            bad.append("%s %d > baseline %d * %.2f" % (m, cur[m], base[m], STATIC_TOL))
    if a.update:
        new = dict(base)
        lowered = []
        for m in METRICS:
            if m not in cur:
                continue
            if cur[m] > base[m]:
                bad.append("--update refuses to raise %s (%s -> %s): a higher baseline is a reviewed hand edit" % (m, base[m], cur[m]))
            elif cur[m] < base[m]:
                new[m] = cur[m]
                lowered.append(m)
        if bad:
            print("FAIL guard-latency: " + "; ".join(bad))
            return 1
        if not lowered:
            print("guard-latency: nothing lower than the baseline; unchanged")
            return 1
        write_baseline(base_path, new)
        print("guard-latency: baseline lowered: " + ", ".join(lowered))
        return 0
    if bad:
        print("FAIL guard-latency: " + "; ".join(bad))
        return 1
    print("ok guard-latency: %s" % ", ".join("%s=%.3f (base %.3f)" % (m, cur[m], base[m]) for m in METRICS if m in cur))
    return 0


if __name__ == "__main__":
    sys.exit(main())
