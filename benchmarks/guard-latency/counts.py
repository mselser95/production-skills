#!/usr/bin/env python3
"""counts.py -- a deterministic, wall-clock-free latency ratchet for the destructive-command guard.

Wall-clock thresholds flake on a loaded host. This tool counts WORK instead: for every corpus command it runs
decide(command, cwd) under sys.setprofile and counts (a) calls of Python functions defined in the guard file and
(b) regex-engine calls made BY the guard file (pattern match/search/sub/split/findall/finditer/fullmatch, the tokenizer's inner loop).
The hash seed is pinned (re-exec with PYTHONHASHSEED=0) and the guard's own time budget lifted, so a row's count
is the same on every run of one Python version (a different Python minor can move it: re-record with --reason).
Those counts do not depend on host speed or load; a loop that goes quadratic, or a re-tokenize per word, raises
them. The ratchet is the TOTAL over all rows and the WORST row.

  python3 -I benchmarks/guard-latency/counts.py GUARD.py [--tests-dir DIR] [--check RATCHET] [--record RATCHET --reason "..."] [--json]

--check fails on a RISE of the total or the worst row, and on a STALE (lowered, not re-recorded) value.
--record rewrites the TSV and needs an explicit --reason (stored as a comment line).
"""
import argparse
import hashlib
import importlib.util
import json
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
RX = frozenset(("match", "search", "sub", "subn", "split", "findall", "finditer", "fullmatch"))


def _measure():
    spec = importlib.util.spec_from_file_location("guard_latency_measure", os.path.join(HERE, "measure.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def count_calls(mod, command, cwd):
    """-> work units of one decide(command, cwd): guard-file Python calls + regex calls."""
    gfile = mod.__file__
    n = [0]

    def prof(frame, event, arg):
        if event == "call":
            if frame.f_code.co_filename == gfile:
                n[0] += 1
        elif event == "c_call":
            if arg.__name__ in RX and frame.f_code.co_filename == gfile:
                n[0] += 1

    sys.setprofile(prof)
    try:
        mod.decide(command, cwd)
    finally:
        sys.setprofile(None)
    return n[0]


def row_id(cmd):
    return hashlib.sha1(cmd.encode("utf-8")).hexdigest()[:12]


def measure_all(guard, tests_dir):
    m = _measure()
    # The guard cuts an analysis off at its wall-clock budget; on a loaded host that would end a row early and
    # make its count depend on load. The count is the measure here, so the budget is lifted for this process.
    mod = m.load_guard(guard)
    if hasattr(mod, "ANALYSIS_BUDGET_S"):
        mod.ANALYSIS_BUDGET_S = 1000000.0
    rows = []
    with tempfile.TemporaryDirectory(prefix="guard-counts.") as fx:
        env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
        repos = {}
        for name in ("main", "feature"):
            repos[name] = os.path.join(fx, name)
            os.makedirs(repos[name])
            for g in (["init", "-q", "-b", name], ["commit", "-q", "--allow-empty", "-m", "x"]):
                subprocess.run(["git", "-C", repos[name]] + g, check=True, env=env, capture_output=True)
        for fname, col, expand in m.CORPORA:
            for c in m.read_corpus(os.path.join(tests_dir, fname), col, expand, repos):
                # the repo paths differ per run: key the row on the command with them masked
                key = c.replace(repos["main"], "@MAIN@").replace(repos["feature"], "@FEAT@")
                rows.append((fname, key, count_calls(mod, c, repos["feature"])))
    return rows


def summarize(rows):
    total = sum(r[2] for r in rows)
    worst = max(rows, key=lambda r: (r[2], r[1])) if rows else ("-", "", 0)
    return {"rows": len(rows), "total": total, "worst": worst[2], "worst_row": row_id(worst[1]),
            "worst_corpus": worst[0], "worst_command": worst[1][:100]}


def read_ratchet(path):
    out = {}
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.rstrip("\n")
            if line and not line.startswith("#"):
                f = line.split("\t")
                out[f[0]] = f[1:]
    return out


def write_ratchet(path, guard, reason, s):
    with open(path, "w", encoding="utf-8") as fh:
        fh.write("# guard-latency work-count ratchet (no wall clock): guard-file Python calls + regex calls per decide().\n")
        fh.write("# Rewritten only by counts.py --record --reason; `--check` fails on a rise or a stale (lowered) value.\n")
        fh.write("# reason: %s\n" % reason.replace("\n", " "))
        fh.write("# guard: %s\n" % os.path.basename(guard))
        fh.write("rows\t%d\n" % s["rows"])
        fh.write("total\t%d\n" % s["total"])
        fh.write("worst\t%d\t%s\n" % (s["worst"], s["worst_row"]))


def check(path, s):
    rec = read_ratchet(path)
    bad = []
    for k in ("total", "worst"):
        if k not in rec:
            bad.append("ratchet has no %s line" % k)
            continue
        want = int(rec[k][0])
        if s[k] > want:
            bad.append("RISE %s: %d > recorded %d%s" % (k, s[k], want,
                       "  (worst row %s: %s)" % (s["worst_row"], s["worst_command"].replace("\n", "\\n")) if k == "worst" else ""))
        elif s[k] < want:
            bad.append("STALE %s: %d < recorded %d (lower the ratchet: --record --reason ...)" % (k, s[k], want))
    if "rows" in rec and int(rec["rows"][0]) != s["rows"]:
        bad.append("corpus size changed: %d rows, recorded %s (re-record with --reason)" % (s["rows"], rec["rows"][0]))
    return bad


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("guard")
    ap.add_argument("--tests-dir", default=os.path.join(HERE, "..", "..", "_shared", "hooks", "tests"))
    ap.add_argument("--check", metavar="RATCHET")
    ap.add_argument("--record", metavar="RATCHET")
    ap.add_argument("--reason")
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args(argv)
    if a.record and a.check:
        print("guard-counts: --check and --record are exclusive", file=sys.stderr)
        return 2
    if a.record and not (a.reason and a.reason.strip()):
        print("guard-counts: --record needs an explicit --reason \"...\"", file=sys.stderr)
        return 2
    s = summarize(measure_all(a.guard, a.tests_dir))
    if a.record:
        write_ratchet(a.record, a.guard, a.reason, s)
        print("guard-counts: recorded total=%d worst=%d over %d rows in %s" % (s["total"], s["worst"], s["rows"], a.record))
        return 0
    if a.check:
        bad = check(a.check, s)
        for b in bad:
            print("FAIL " + b)
        print("guard-counts ratchet: %s (total %d, worst %d, %d rows)" % ("FAIL" if bad else "ok", s["total"], s["worst"], s["rows"]))
        return 1 if bad else 0
    if a.json:
        print(json.dumps(s, indent=1, sort_keys=True))
    else:
        print("guard: %s\nrows %d  total %d  worst %d (%s %s: %s)" % (a.guard, s["rows"], s["total"], s["worst"], s["worst_corpus"], s["worst_row"], s["worst_command"].replace("\n", "\\n")))
    return 0


def _pin_hash_seed():
    """Set iteration order depends on str hashing; a randomised seed moves a row's count by a few percent. Re-exec once
    with PYTHONHASHSEED=0 (python -I would ignore it, so the child runs `-s -B`; sys.path[0] is this directory)."""
    if os.environ.get("PYTHONHASHSEED") != "0":
        os.execve(sys.executable, [sys.executable, "-s", "-B", os.path.abspath(__file__)] + sys.argv[1:],
                  dict(os.environ, PYTHONHASHSEED="0"))


if __name__ == "__main__":
    _pin_hash_seed()
    sys.exit(main())
