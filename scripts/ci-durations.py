#!/usr/bin/env python3
"""ci-durations.py -- compare the repo's time-budget rows with what CI measured, per suite and gate.

Usage: python3 -I -B scripts/ci-durations.py [--runs N] [--repo OWNER/NAME] [--fixture FILE] [--dump FILE]
                                              [--ratio R] [--min-diff S] [--root DIR]

Source of truth for "reality": the run-once results lines (v3, `duration_ms` in column 5, id in column 2) that every
CI job uploads as an artifact (`shard-<i>` and `fast-lines`), for the last N successful master pushes. The medians
across runs are machine-measured on one runner class, unlike a host run under unknown load.
  --fixture FILE  read {"runs":[{"id":"1","durations":{"<id>":<seconds>,...}}]} instead of calling `gh api` (hermetic).
  --dump FILE     write the live data in that fixture shape (so a fixture can be captured once).
  --ratio R       a row is STALE when it differs from the CI median by more than R x either way (default 1.5).
  --min-diff S    ...and by more than S seconds (default 5), so a 2 s gate never flags on noise.
Rows read: benchmarks/selftest-weights.tsv (suite<TAB>s), benchmarks/time-budget.tsv exceptions (name<TAB>s<TAB>reason;
the two `*` defaults are skipped). Output, one line per name: `STALE|ok|MISSING name ci_median weight budget`.
MISSING = a row names something no CI run measured. Exit 1 when any STALE or MISSING, else 0. Read-only.
"""
import io, json, os, statistics, subprocess, sys, zipfile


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


def parse_results(text):
    out = {}
    for raw in text.splitlines():
        f = raw.split("\t")
        if len(f) == 14 and f[0] == "v3" and f[4].isdigit():
            out[f[1]] = max(out.get(f[1], 0.0), int(f[4]) / 1000.0)
    return out


def gh(args, binary=False):
    r = subprocess.run(["gh", "api"] + args, capture_output=True)
    if r.returncode != 0:
        die("gh api %s failed: %s" % (args[0], r.stderr.decode()[:200]))
    return r.stdout if binary else r.stdout.decode()


def live_runs(repo, n):
    ids = gh(["repos/%s/actions/runs?branch=master&status=success&event=push&per_page=%d" % (repo, n),
              "--jq", ".workflow_runs[].id"]).split()
    runs = []
    for rid in ids[:n]:
        arts = json.loads(gh(["repos/%s/actions/runs/%s/artifacts?per_page=100" % (repo, rid)]))["artifacts"]
        dur = {}
        for a in arts:
            if a["expired"] or not (a["name"].startswith("shard-") or a["name"] == "fast-lines"):
                continue
            z = zipfile.ZipFile(io.BytesIO(gh(["repos/%s/actions/artifacts/%d/zip" % (repo, a["id"])], True)))
            if "results.tsv" in z.namelist():
                dur.update(parse_results(z.read("results.tsv").decode("utf-8", "replace")))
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


def main(argv):
    opts = {"--runs": "5", "--repo": "mselser95/production-skills", "--fixture": None, "--dump": None,
            "--ratio": "1.5", "--min-diff": "5", "--root": os.path.dirname(os.path.dirname(os.path.abspath(__file__)))}
    i = 0
    while i < len(argv):
        if argv[i] not in opts or i + 1 >= len(argv):
            die("bad argument %r (see the docstring)" % argv[i])
        opts[argv[i]] = argv[i + 1]
        i += 2
    root = opts["--root"]
    weights = read_rows(os.path.join(root, "benchmarks", "selftest-weights.tsv"))
    budget = read_rows(os.path.join(root, "benchmarks", "time-budget.tsv"))
    if opts["--fixture"]:
        try:
            runs = json.load(open(opts["--fixture"], encoding="utf-8"))["runs"]
        except (OSError, ValueError, KeyError) as e:
            die("bad fixture: %s" % e)
    else:
        runs = live_runs(opts["--repo"], int(opts["--runs"]))
    if not runs:
        die("no run with durations (nothing was checked)")
    if opts["--dump"]:
        json.dump({"runs": runs}, open(opts["--dump"], "w"))
    lines, bad = analyse(runs, weights, budget, float(opts["--ratio"]), float(opts["--min-diff"]))
    print("status\tname\tci_median_s\tweight_s\tbudget_s")
    print("\n".join(lines))
    print("ci-durations: %d run(s), %d name(s), %d STALE/MISSING" % (len(runs), len(lines), bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
