#!/usr/bin/env python3
"""time-budget-check.py -- enforce benchmarks/time-budget.tsv (U03: every check runs within a time budget).

Usage: python3 -I -B scripts/time-budget-check.py [--budget FILE] [--weights [FILE]] [--results FILE [--run ID]]
                                                  [--tolerance X] [--advisory-suites] [--gate-list FILE]

  --weights   the HARD check, hermetic: every suite row of benchmarks/selftest-weights.tsv (seconds measured locally) must be
              within the suite default (60 s) or have an exception row; an exception allows its number times the tolerance.
              A stale exception (the suite or gate no longer exists, or the suite is back under the default) is a failure.
              Gate names are resolved with `bash scripts/evidence-record.sh --list all` (or --gate-list FILE, one id per line).
  --results   a run-once results file (v3, 14 columns, `duration_ms` in column 5, id in column 2; `selftest:<suite>` lines are
              suites, every other id a gate): every measured id must be within its ceiling times the tolerance. --run keeps only
              the lines of that run id. Several lines of one id: the slowest counts.
  --tolerance runner-noise factor (default 1.5): a measurement fails only above ceiling * tolerance.
  --advisory-suites  in --results, a suite over its limit is a WARN (printed, exit 0): CI selftest timings are far noisier than gates.
Exit 0 ok (warnings allowed), 1 a finding, 2 usage or an unreadable input (nothing was checked: never a pass).
"""
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)


def die(msg):
    print("time-budget-check: " + msg, file=sys.stderr)
    sys.exit(2)


def read_budget(path):
    defaults, exc = {}, {}
    try:
        lines = open(path, encoding="utf-8").read().splitlines()
    except OSError as e:
        die("cannot read budget %s: %s" % (path, e))
    for n, raw in enumerate(lines, 1):
        if not raw.strip() or raw.lstrip().startswith("#"):
            continue
        f = raw.split("\t")
        if len(f) < 2 or not f[0] or not f[1].isdigit():
            die("%s:%d: malformed row (need name<TAB>seconds[<TAB>reason])" % (path, n))
        name, sec = f[0], int(f[1])
        if name.startswith("*"):
            if name not in ("*gate", "*suite") or name in defaults:
                die("%s:%d: bad or duplicate default row %s" % (path, n, name))
            defaults[name] = sec
        else:
            if name in exc:
                die("%s:%d: duplicate exception %s" % (path, n, name))
            if len(f) < 3 or not f[2].strip():
                die("%s:%d: exception %s has no reason" % (path, n, name))
            exc[name] = sec
    if "*gate" not in defaults or "*suite" not in defaults:
        die("%s: both default rows (*gate, *suite) are required" % path)
    return defaults, exc


# weights-py:begin (this block is copied VERBATIM into scripts/shard-model.py and scripts/time-budget-check.py as their lone-copy fallback; the selftest pins the copies)
MIN_WEIGHT = 1
MAX_WEIGHT = 1e300
BAD_BYTE = re.compile(rb"[^\t -~]")
SKIP = re.compile(r"[ \t]*(#.*)?")
NUMBER = re.compile(r"[0-9]+(\.[0-9]+)?")


def load_weights(path):
    rows = {}
    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError as e:
        raise ValueError("cannot read %s: %s" % (path, e))
    lines = data.split(b"\n")
    if lines and lines[-1] == b"":
        lines.pop()
    for n, rawb in enumerate(lines, 1):
        if BAD_BYTE.search(rawb):
            raise ValueError("%s:%d: a byte outside TAB and printable ASCII (CR, NEL, U+2028, non-ASCII, control): %r" % (path, n, rawb))
        raw = rawb.decode("latin-1")  # every byte is printable ASCII or TAB here (BAD_BYTE above), so this is exact
        if SKIP.fullmatch(raw):
            continue
        parts = raw.split("\t")
        if len(parts) != 2 or not parts[0] or not NUMBER.fullmatch(parts[1]):
            raise ValueError("%s:%d: malformed row: %s" % (path, n, raw))
        v = float(parts[1])
        if v < MIN_WEIGHT:
            raise ValueError("%s:%d: weight below %d s (a suite never costs 0): %s" % (path, n, MIN_WEIGHT, raw))
        if v > MAX_WEIGHT:
            raise ValueError("%s:%d: weight above %g: %s" % (path, n, MAX_WEIGHT, raw))
        rows[parts[0]] = v
    if not rows:
        raise ValueError("%s: no weight row (an empty or comment-only file is refused)" % path)
    return rows
# weights-py:end


def read_weights(path):
    # the ONE shared rule: weights-validate.py when it sits beside this script, else the VERBATIM copy above (a lone copy of this script); never a laxer reader
    wvp = os.path.join(HERE, "weights-validate.py")
    loader = load_weights
    if os.path.exists(wvp):
        import importlib.util
        sp = importlib.util.spec_from_file_location("weights_validate", wvp)
        wv = importlib.util.module_from_spec(sp)
        sp.loader.exec_module(wv)
        loader = wv.load_weights
    try:
        return loader(path)
    except ValueError as e:
        die(str(e))


def gate_ids(gate_list):
    if gate_list:
        try:
            return set(x for x in open(gate_list, encoding="utf-8").read().split("\n") if x)
        except OSError as e:
            die("cannot read gate list: %s" % e)
    r = subprocess.run(["bash", os.path.join(ROOT, "scripts", "evidence-record.sh"), "--list", "all"],
                       capture_output=True, text=True, cwd=ROOT)
    if r.returncode != 0:
        die("evidence-record.sh --list all failed: " + r.stderr.strip()[:200])
    return set(x for x in r.stdout.split("\n") if x)


def main(argv):
    budget = os.path.join(ROOT, "benchmarks", "time-budget.tsv")
    weights = results = run = gate_list = None
    tol, advisory = 1.5, False
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--advisory-suites":
            advisory = True
        elif a == "--weights":
            weights = os.path.join(ROOT, "benchmarks", "selftest-weights.tsv")
            if i + 1 < len(argv) and not argv[i + 1].startswith("--"):
                i += 1
                weights = argv[i]
        elif a in ("--budget", "--results", "--run", "--tolerance", "--gate-list"):
            i += 1
            if i >= len(argv):
                die("%s needs a value" % a)
            v = argv[i]
            if a == "--budget":
                budget = v
            elif a == "--results":
                results = v
            elif a == "--run":
                run = v
            elif a == "--gate-list":
                gate_list = v
            else:
                try:
                    tol = float(v)
                except ValueError:
                    die("--tolerance needs a number")
                if tol < 1:
                    die("--tolerance must be >= 1")
        else:
            die("unknown argument %s" % a)
        i += 1
    if weights is None and results is None:
        die("nothing to check: give --weights and/or --results")
    defaults, exc = read_budget(budget)
    fails, warns, checked = [], [], 0

    if weights is not None:
        w = read_weights(weights)
        gates = gate_ids(gate_list)
        for name in sorted(w):
            checked += 1
            if name in exc:
                limit = exc[name] * tol
                if w[name] > limit:
                    fails.append("%s: weight %d s exceeds its exception %d s by more than %.2gx" % (name, w[name], exc[name], tol))
            elif w[name] > defaults["*suite"]:
                fails.append("%s: weight %d s is over the %d s suite ceiling and has no exception row in %s"
                             % (name, w[name], defaults["*suite"], os.path.basename(budget)))
        for name in sorted(exc):
            if name in w:
                if w[name] <= defaults["*suite"]:
                    fails.append("%s: stale exception (weight %d s is within the %d s default; delete the row)" % (name, w[name], defaults["*suite"]))
            elif name not in gates:
                fails.append("%s: stale exception (no such suite in the weights table and no such gate)" % name)

    if results is not None:
        worst = {}
        try:
            for raw in open(results, encoding="utf-8").read().splitlines():
                f = raw.split("\t")
                if len(f) != 14 or f[0] != "v3" or not f[4].isdigit():
                    continue
                if run is not None and f[9] != run:
                    continue
                s = int(f[4]) / 1000.0
                worst[f[1]] = max(worst.get(f[1], 0.0), s)
        except OSError as e:
            die("cannot read results %s: %s" % (results, e))
        if not worst:
            die("%s: no usable result line%s (nothing was checked)" % (results, " for run " + run if run else ""))
        for ident in sorted(worst):
            checked += 1
            suite = ident.startswith("selftest:")
            name = ident[len("selftest:"):] if suite else ident
            ceil = exc.get(name, defaults["*suite" if suite else "*gate"])
            if worst[ident] > ceil * tol:
                msg = "%s: measured %.1f s exceeds the %d s ceiling by more than %.2gx" % (ident, worst[ident], ceil, tol)
                (warns if (suite and advisory) else fails).append(msg)

    for m in warns:
        print("WARN  " + m)
    for m in fails:
        print("FAIL  " + m)
    print("time-budget: checked %d, %d failure(s), %d warning(s)" % (checked, len(fails), len(warns)))
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
