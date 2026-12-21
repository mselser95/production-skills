#!/usr/bin/env python3
"""ci-durations.py -- compare the repo's time-budget rows with what CI measured, per suite and gate.

Usage: python3 -I -B scripts/ci-durations.py [--runs N] [--repo OWNER/NAME] [--fixture FILE | --artifacts DIR] [--cache DIR] [--dump FILE]
                                              [--ratio R] [--min-diff S] [--root DIR] [--write]

Source of truth for "reality": the run-once results lines (v3, `duration_ms` in column 5, id in column 2) that every
CI job uploads as an artifact (`shard-<i>` and `fast-lines`), for the last N successful master pushes. The medians
across runs are machine-measured on one runner class, unlike a host run under unknown load.
  --fixture FILE  read {"runs":[{"id":"1","durations":{"<id>":<seconds>,...}}]} instead of calling `gh api` (hermetic).
  --artifacts DIR read DIR/<run>/**/results*.tsv (one subdir per run, the artifacts' own shape; a line with exit != 0 is NOT a
                  measurement and is dropped) instead of calling `gh api`. Live runs are cached per run id under --cache
                  (default ~/.cache/ci-durations): a finished run is downloaded once. `make weights-from-ci RUNS=N [ARGS=--write]`.
  --dump FILE     write the live data in that fixture shape (so a fixture can be captured once).
  --ratio R       a row is STALE when it differs from the CI median by more than R x either way (default 1.5).
  --min-diff S    ...and by more than S seconds (default 5), so a 2 s gate never flags on noise.
Rows read: benchmarks/selftest-weights.tsv (suite<TAB>s), benchmarks/time-budget.tsv exceptions (name<TAB>s<TAB>reason;
the two `*` defaults are skipped). Output, one line per name: `STALE|ok|MISSING name ci_median weight budget`.
MISSING = a row names something no CI run measured. Exit 1 when any STALE or MISSING, else 0. Read-only unless --write.
  --write         rewrite the rows from the CI median (comments and column format kept; a name no run measured is never touched):
                  selftest-weights.tsv: a STALE row (by --ratio/--min-diff) becomes the median rounded to the nearest second (min 1),
                  an accurate row is left alone, except one on the other side of the 60 s suite default from the median (the check
                  ties an exception to a weight over the default). time-budget.tsv exceptions with CI data: the row becomes the
                  median rounded UP; a suite row whose median is under the 60 s suite default (a gate: under its default) is
                  deleted; a suite or gate over 60 s with no row gets one ("over R37 budget: debt"). Exit 0 after writing.
"""
import io, json, math, os, re, statistics, subprocess, sys, zipfile


def die(msg):
    print("ci-durations: " + msg, file=sys.stderr)
    sys.exit(2)


def read_rows(path, three=False):
    rows = {}
    try:
        lines = open(path, encoding="utf-8").read().splitlines()
    except OSError as e:
        die("cannot read %s: %s" % (path, e))
    for raw in lines:
        if not raw or raw.startswith("#"):
            continue
        f = raw.split("\t")
        if len(f) < 2 or f[0].startswith("*") or not f[1].isdigit():
            continue
        rows[f[0]] = int(f[1])
    return rows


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
    """benchmarks/selftest-weights.tsv through the ONE shared rule (scripts/weights-validate.py when it sits beside this script, else the VERBATIM copy above: a lone
    copy of this script); a bad row is exit 2 here too, never a silently skipped row."""
    wvp = os.path.join(os.path.dirname(os.path.abspath(__file__)), "weights-validate.py")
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


def parse_results(text):
    out = {}
    for raw in text.splitlines():
        f = raw.split("\t")
        # a FAILED line (exit != 0) is not a measurement of the suite: it may have died early
        if len(f) == 14 and f[0] == "v3" and f[3] == "0" and f[4].isdigit():
            out[f[1]] = max(out.get(f[1], 0.0), int(f[4]) / 1000.0)
    return out


def gh(args, binary=False):
    r = subprocess.run(["gh", "api"] + args, capture_output=True)
    if r.returncode != 0:
        die("gh api %s failed: %s" % (args[0], r.stderr.decode()[:200]))
    return r.stdout if binary else r.stdout.decode()


def default_cache():
    return os.path.join(os.environ.get("XDG_CACHE_HOME") or os.path.join(os.path.expanduser("~"), ".cache"), "ci-durations")


def load_run_dir(path):
    """A run's artifacts on disk: every results*.tsv under path is a run-once results file."""
    dur = {}
    for dp, _, fns in sorted(os.walk(path)):
        for fn in sorted(fns):
            if fn.endswith(".tsv") and fn.startswith("results"):
                with open(os.path.join(dp, fn), encoding="utf-8", errors="replace") as fh:
                    for k, v in parse_results(fh.read()).items():
                        dur[k] = max(dur.get(k, 0.0), v)
    return dur


def live_runs(repo, n, cache):
    ids = gh(["repos/%s/actions/runs?branch=master&status=success&event=push&per_page=%d" % (repo, n),
              "--jq", ".workflow_runs[].id"]).split()
    runs = []
    for rid in ids[:n]:
        rdir = os.path.join(cache, str(rid))
        if not os.path.isdir(rdir):  # a finished run's artifacts never change: download once
            arts = json.loads(gh(["repos/%s/actions/runs/%s/artifacts?per_page=100" % (repo, rid)]))["artifacts"]
            tmp = rdir + ".part"
            os.makedirs(tmp, exist_ok=True)
            for a in arts:
                if a["expired"] or not (a["name"].startswith("shard-") or a["name"] == "fast-lines"):
                    continue
                z = zipfile.ZipFile(io.BytesIO(gh(["repos/%s/actions/artifacts/%d/zip" % (repo, a["id"])], True)))
                if "results.tsv" in z.namelist():
                    with open(os.path.join(tmp, "results-%d.tsv" % a["id"]), "wb") as fh:
                        fh.write(z.read("results.tsv"))
            os.replace(tmp, rdir)
        dur = load_run_dir(rdir)
        if dur:
            runs.append({"id": str(rid), "durations": dur})
    return runs


def analyse(runs, weights, budget, ratio, min_diff):
    """Returns (report lines, number of problems)."""
    seen = {}
    for r in runs:
        for k, v in r["durations"].items():
            seen.setdefault(k, []).append(v)
    med = {k: statistics.median(v) for k, v in seen.items()}
    names = sorted(set(weights) | set(budget))
    lines, bad = [], 0
    for name in names:
        w, b = weights.get(name), budget.get(name)
        key = name if name in med else "selftest:" + name
        fmt = lambda x: "-" if x is None else ("%g" % x)
        if key not in med:
            lines.append("MISSING\t%s\t-\t%s\t%s" % (name, fmt(w), fmt(b)))
            bad += 1
            continue
        m = med[key]
        stale = any(row is not None and abs(row - m) > min_diff and (row > m * ratio or row * ratio < m)
                    for row in (w, b))
        lines.append("%s\t%s\t%.1f\t%s\t%s" % ("STALE" if stale else "ok", name, m, fmt(w), fmt(b)))
        bad += stale
    return lines, bad


def medians(runs):
    seen = {}
    for r in runs:
        for k, v in r["durations"].items():
            seen.setdefault(k, []).append(v)
    return {k: statistics.median(v) for k, v in seen.items()}


def ci_of(med, name):
    return med.get(name, med.get("selftest:" + name))


def rewrite(path, fn):
    """fn(fields) -> new fields, or None to delete the row. Comments/blank lines pass through. Returns rows changed."""
    out, changed = [], 0
    for raw in open(path, encoding="utf-8").read().split("\n"):
        f = raw.split("\t")
        if not raw or raw.startswith("#") or len(f) < 2 or f[0].startswith("*") or not f[1].isdigit():
            out.append(raw)
            continue
        new = fn(f)
        changed += new is None or new != f
        if new is not None:
            out.append("\t".join(new))
    open(path, "w", encoding="utf-8").write("\n".join(out))
    return changed


def write_rows(runs, root, ratio, min_diff):
    med = medians(runs)
    wpath = os.path.join(root, "benchmarks", "selftest-weights.tsv")
    bpath = os.path.join(root, "benchmarks", "time-budget.tsv")
    weights, budget = read_weights(wpath), read_rows(bpath)
    gate_default = 15
    for raw in open(bpath, encoding="utf-8").read().splitlines():
        f = raw.split("\t")
        if f[0] == "*gate" and len(f) > 1 and f[1].isdigit():
            gate_default = int(f[1])

    def wfn(f):
        m = ci_of(med, f[0])
        w = float(f[1])
        if m is None:
            return f
        stale = abs(w - m) > min_diff and (w > m * ratio or w * ratio < m)
        if stale or (m > 60) != (w > 60):
            return [f[0], str(max(1, int(m + 0.5)))] + f[2:]
        return f

    def bfn(f):
        m = ci_of(med, f[0])
        if m is None:
            return f
        if m < (60 if f[0] in weights else gate_default):
            return None
        return [f[0], str(int(math.ceil(m)))] + f[2:]

    changed = rewrite(wpath, wfn) + rewrite(bpath, bfn)
    adds = []
    for name in sorted(set(weights) | set(k for k in med if not k.startswith("selftest:"))):
        m = ci_of(med, name)
        if m is not None and m > 60 and name not in budget:
            adds.append("%s\t%d\tover R37 budget: debt (CI median of the last %d master runs)" % (name, math.ceil(m), len(runs)))
    if adds:
        with open(bpath, "a", encoding="utf-8") as fh:
            fh.write("# --- over the default, measured in CI (ci-durations.py --write)\n" + "\n".join(adds) + "\n")
    return changed + len(adds), adds


def main(argv):
    write = "--write" in argv
    argv = [a for a in argv if a != "--write"]
    opts = {"--runs": "5", "--repo": "mselser95/production-skills", "--fixture": None, "--artifacts": None, "--cache": default_cache(), "--dump": None,
            "--ratio": "1.5", "--min-diff": "5", "--root": os.path.dirname(os.path.dirname(os.path.abspath(__file__)))}
    i = 0
    while i < len(argv):
        if argv[i] not in opts or i + 1 >= len(argv):
            die("bad argument %r (see the docstring)" % argv[i])
        opts[argv[i]] = argv[i + 1]
        i += 2
    root = opts["--root"]
    weights = read_weights(os.path.join(root, "benchmarks", "selftest-weights.tsv"))
    budget = read_rows(os.path.join(root, "benchmarks", "time-budget.tsv"))
    if opts["--fixture"]:
        try:
            runs = json.load(open(opts["--fixture"], encoding="utf-8"))["runs"]
        except (OSError, ValueError, KeyError) as e:
            die("bad fixture: %s" % e)
    elif opts["--artifacts"]:  # DIR/<run>/<anything>/results*.tsv, one subdir per run
        try:
            runs = [{"id": d, "durations": load_run_dir(os.path.join(opts["--artifacts"], d))}
                    for d in sorted(os.listdir(opts["--artifacts"])) if os.path.isdir(os.path.join(opts["--artifacts"], d))]
        except OSError as e:
            die("bad artifacts dir: %s" % e)
        runs = [r for r in runs if r["durations"]]
    else:
        runs = live_runs(opts["--repo"], int(opts["--runs"]), opts["--cache"])
    if not runs:
        die("no run with durations (nothing was checked)")
    if opts["--dump"]:
        json.dump({"runs": runs}, open(opts["--dump"], "w"))
    if write:
        n, adds = write_rows(runs, root, float(opts["--ratio"]), float(opts["--min-diff"]))
        print("ci-durations: --write changed %d row(s), %d added to time-budget.tsv" % (n, len(adds)))
        return 0
    lines, bad = analyse(runs, weights, budget, float(opts["--ratio"]), float(opts["--min-diff"]))
    print("status\tname\tci_median_s\tweight_s\tbudget_s")
    print("\n".join(lines))
    print("ci-durations: %d run(s), %d name(s), %d STALE/MISSING" % (len(runs), len(lines), bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
