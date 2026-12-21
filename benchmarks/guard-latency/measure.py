#!/usr/bin/env python3
"""measure.py -- latency of the destructive-command guard (_shared/hooks/destructive-guard.py).

The guard runs on EVERY Bash tool call, so its latency is user-visible. This tool imports a guard ONCE, in
process, from the path given as an argument (any revision: `git show <rev>:_shared/hooks/destructive-guard.py`
copied to a scratch file), then times `decide(command, cwd)` for each command of the four corpora over N repeats
and prints p50/p95/p99/max per corpus plus the 10 slowest commands. A separate cold measurement times ONE fresh
subprocess invocation, hook-style (stdin JSON), import + analysis + exit, which is what a tool call pays.

  python3 -I benchmarks/guard-latency/measure.py GUARD.py [--repeats N] [--tests-dir DIR] [--no-cold] [--json]

The numbers depend on the host and its load: this tool reports them, it asserts no threshold. Setting
DESTRUCTIVE_GUARD_LOG-style side effects is avoided: decide() is called, never main(), in the warm loop.
"""
import argparse
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import time

CORPORA = (  # (file, index of the command column, expands @MAIN@/@FEAT@)
    ("commands.tsv", 3, True),
    ("heldout-commands.tsv", 3, False),
    ("recall-heldout.tsv", 6, False),
    ("shell-diff-cases.tsv", 3, False),
)


def load_guard(path):
    spec = importlib.util.spec_from_file_location("guard_under_test", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def read_corpus(path, col, expand, repos):
    cmds = []
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            if not line.strip() or line.startswith("#"):
                continue
            parts = line.rstrip("\n").split("\t", col)
            if len(parts) <= col:
                continue
            c = parts[col].replace("\\n", "\n")
            if expand:
                c = c.replace("@MAIN@", repos["main"]).replace("@FEAT@", repos["feature"])
            cmds.append(c)
    return cmds


def pct(sorted_ns, p):
    """Nearest-rank percentile of an ascending list, in ns."""
    if not sorted_ns:
        return 0
    k = max(0, min(len(sorted_ns) - 1, -(-len(sorted_ns) * p // 100) - 1))
    return sorted_ns[int(k)]


def time_corpus(mod, cmds, repeats, cwd):
    """-> (samples_ns, per-command best-of-nothing: list of (max_ns over repeats, command))."""
    samples = []
    worst = []
    for c in cmds:
        mx = 0
        for _ in range(repeats):
            t0 = time.perf_counter_ns()
            mod.decide(c, cwd)
            dt = time.perf_counter_ns() - t0
            samples.append(dt)
            mx = max(mx, dt)
        worst.append((mx, c))
    return samples, worst


def stats(samples):
    s = sorted(samples)
    return {"n": len(s), "p50_ms": pct(s, 50) / 1e6, "p95_ms": pct(s, 95) / 1e6,
            "p99_ms": pct(s, 99) / 1e6, "max_ms": (s[-1] / 1e6 if s else 0.0)}


def cold(guard_path, cwd):
    """One fresh interpreter, stdin JSON like the hook contract; wall time of the whole process, in ms."""
    payload = json.dumps({"tool_name": "Bash", "tool_input": {"command": "ls -la"}, "cwd": cwd, "session_id": "guard-latency"})
    env = dict(os.environ, DESTRUCTIVE_GUARD_DISABLE="1")
    t0 = time.perf_counter_ns()
    p = subprocess.run([sys.executable, "-I", guard_path], input=payload, text=True, capture_output=True, env=env)
    return {"wall_ms": (time.perf_counter_ns() - t0) / 1e6, "rc": p.returncode}


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("guard")
    ap.add_argument("--repeats", type=int, default=5)
    ap.add_argument("--tests-dir", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "_shared", "hooks", "tests"))
    ap.add_argument("--no-cold", action="store_true")
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args(argv)
    if a.repeats < 1:
        ap.error("--repeats must be >= 1")
    mod = load_guard(a.guard)
    out = {"guard": a.guard, "repeats": a.repeats, "corpora": {}, "slowest": []}
    with tempfile.TemporaryDirectory(prefix="guard-latency.") as fx:
        env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
        repos = {}
        for name in ("main", "feature"):
            repos[name] = os.path.join(fx, name)
            os.makedirs(repos[name])
            for g in (["init", "-q", "-b", name], ["commit", "-q", "--allow-empty", "-m", "x"]):
                subprocess.run(["git", "-C", repos[name]] + g, check=True, env=env, capture_output=True)
        every = []
        allsamples = []
        for fname, col, expand in CORPORA:
            cmds = read_corpus(os.path.join(a.tests_dir, fname), col, expand, repos)
            samples, worst = time_corpus(mod, cmds, a.repeats, repos["feature"])
            out["corpora"][fname] = dict(stats(samples), commands=len(cmds))
            allsamples += samples
            every += [(ns, fname, c) for ns, c in worst]
        out["corpora"]["ALL"] = dict(stats(allsamples), commands=sum(v["commands"] for v in out["corpora"].values()))
        every.sort(key=lambda r: -r[0])
        out["slowest"] = [{"ms": ns / 1e6, "corpus": f, "command": c[:100]} for ns, f, c in every[:10]]
        if not a.no_cold:
            out["cold"] = cold(a.guard, repos["feature"])
    if a.json:
        print(json.dumps(out, indent=1))
        return 0
    print("guard: %s  repeats: %d" % (a.guard, a.repeats))
    print("%-24s %6s %8s %9s %9s %9s %9s" % ("corpus", "cmds", "samples", "p50 ms", "p95 ms", "p99 ms", "max ms"))
    for k, v in out["corpora"].items():
        print("%-24s %6d %8d %9.3f %9.3f %9.3f %9.3f" % (k, v["commands"], v["n"], v["p50_ms"], v["p95_ms"], v["p99_ms"], v["max_ms"]))
    print("10 slowest commands (worst repeat):")
    for r in out["slowest"]:
        print("  %9.3f ms  %-22s %s" % (r["ms"], r["corpus"], r["command"].replace("\n", "\\n")))
    if "cold" in out:
        print("cold subprocess (python -I, hook stdin JSON): %.1f ms rc=%d" % (out["cold"]["wall_ms"], out["cold"]["rc"]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
