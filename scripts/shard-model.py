#!/usr/bin/env python3
"""shard-model.py -- ONE model of a selftests shard's wall time, shared by the planner's prediction and the budget check.

  shard_wall = a * sum(weights of the shard's suites) + b * max(weight) + c          (seconds, the JOB's wall: queue excluded)

The weights are benchmarks/selftest-weights.tsv (per-suite CI medians). A shard runs its suites in a pool of 4 (ubuntu-latest, SELFTEST_JOBS
default min(4, CPUs)): a is therefore near 1/4 of the contention-adjusted sum, b is the tail (the longest suite cannot be split across workers),
c is the job's fixed overhead (checkout + tool installs + upload). The coefficients live in benchmarks/shard-model.tsv; `fit` refits them.

Usage:
  shard-model.py fit DIR [--holdout K] [--write FILE]   DIR/<run id>/{jobs.jsonl,results-<shard>.tsv} (what `fetch` writes). Fits on
                                                       the runs, prints the coefficients and the error; --holdout K fits on all but the
                                                       K newest runs and reports the error ON those. --write rewrites the model file.
  shard-model.py fetch DIR [--runs N] [--repo O/R]     downloads the last N green master push runs (gh api) into DIR (a finished run once).
  shard-model.py fit-live [--runs N] [--write]         fetch into the cache dir, then fit (`make shard-model-fit`).
  shard-model.py predict PLAN [--weights F] [--model F] [--strict] [--run] [--slots K] [--reweigh-date D] PLAN (`-` = stdin) = `evidence-record.sh --shard-plan N` output (`index<TAB>suite`): one line per
                                                       shard: `shard<TAB>sum<TAB>max<TAB>predicted`, then (with --run) a `run` line (floor / queue / phase / slots) and a `max`/`p90`/`budget` summary.
  shard-model.py check PLAN [--weights F] [--model F] [--debt F] [--strict]  exit 1 when a shard's PREDICTED wall is over the budget (110 s) and it holds no
                                                       suite with a row in benchmarks/time-budget.tsv (that is DEBT, printed, not a finding).
Exit 0 ok, 1 a finding, 2 usage or unreadable input (nothing checked: never a pass).

EXTRAPOLATION GUARD (p305): the model is fitted in ONE regime of shard count N (the comment line `# fitted-shards: MIN..MAX` of the model file is the range
of N the fit saw; `fit` writes it). The 16-shard prediction of 108 s was a 32-shard fit extrapolated: it measured 244 s. `predict` / `check` count the
shards of the PLAN and, when that N is outside [n_min, n_max], print a loud `WARNING ... EXTRAPOLATION` on stderr; with --strict it is exit 2
(nothing predicted). A model file without that line has no range and is not guarded.
Beside N: `# fitted-sum: MIN..MAX` (the per-shard weight sums, s) is read the same way and warns `SUM RANGE` (+-25%; --strict refuses) when a shard of the plan
carries a sum outside it, whatever N is; `# fitted: YYYY-MM-DD` (the fit's UTC day) prints `WARN ... STALE FIT` when selftest-weights.tsv's newest commit
(git log; not in a shallow clone) is a later day. MAKESPAN FLOOR: every shard is at least c + sum / POOL(4), and the `run` line is the shard phase
of the whole plan on min(20, N) granted slots (--slots K): floor = max(total predicted work / slots, longest shard), queue = the longest wait of a shard FIFO in plan
order, phase = the FIFO end (>= floor). Not modelled: the jobs after the shard phase, and any contention (a shard's wall at a sum outside the fit).
"""
import datetime
import io
import json
import os
import re
import statistics
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
MODEL = os.path.join(ROOT, "benchmarks", "shard-model.tsv")
WEIGHTS = os.path.join(ROOT, "benchmarks", "selftest-weights.tsv")
DEBT = os.path.join(ROOT, "benchmarks", "time-budget.tsv")
A_FLOOR = 0.02
KEYS = ("a", "b", "c", "err_p90", "err_max", "n", "budget")
RUNNER_CAP = 20  # hosted-runner jobs the repo may run at once (queue term); `--slots K` = the slots the shard phase is actually granted
POOL = 4  # suites a shard runs at once (SELFTEST_JOBS default min(4, CPUs)): a shard cannot finish before its sum / POOL
SUM_SLACK = 0.25  # a shard's weight sum may sit this far outside the fitted sums before the guard speaks (the plan drifts a little each time a suite is added)
SUM_RE = re.compile(r"^# fitted-sum: (\d+)\.\.(\d+)\s*$", re.M)  # optional comment line: the range of per-shard weight SUMS the fit saw
DATE_RE = re.compile(r"^# fitted: (\d{4}-\d{2}-\d{2})\s*$", re.M)  # optional comment line: the UTC day the fit was made
RANGE_RE = re.compile(r"^# fitted-shards: (\d+)\.\.(\d+)\s*$", re.M)  # optional comment line: the range of shard counts the fit saw (a comment, so the key set is unchanged)


def die(msg, code=2):
    print("shard-model: " + msg, file=sys.stderr)
    sys.exit(code)


def read_kv(path):
    kv = {}
    try:
        lines = open(path, encoding="utf-8").read().splitlines()
    except OSError as e:
        die("cannot read %s: %s" % (path, e))
    for raw in lines:
        if not raw.strip() or raw.lstrip().startswith("#"):
            continue
        f = raw.split("\t")
        if len(f) < 2:
            die("%s: malformed row: %r" % (path, raw))
        try:
            kv[f[0]] = float(f[1])
        except ValueError:
            die("%s: not a number: %r" % (path, raw))
    for k in KEYS:
        if k not in kv:
            die("%s: missing key %s" % (path, k))
    text = open(path, encoding="utf-8").read()
    rng = RANGE_RE.search(text)
    if rng:
        kv["n_min"], kv["n_max"] = float(rng.group(1)), float(rng.group(2))
    sm = SUM_RE.search(text)
    if sm:
        kv["sum_min"], kv["sum_max"] = float(sm.group(1)), float(sm.group(2))
    dt = DATE_RE.search(text)
    if dt:
        kv["fitted"] = dt.group(1)
    return kv


def range_warning(model, n_shards):
    """None when N is inside the fitted range (or the model has none), else the warning text."""
    if "n_min" not in model or n_shards == 0:
        return None
    if model["n_min"] <= n_shards <= model["n_max"]:
        return None
    return ("WARNING shard-model: EXTRAPOLATION: the plan has %d shards but the model was fitted on %d..%d shards; the prediction is NOT a "
            "measurement (the 32-shard fit predicted 108 s at 16 shards, 244 s was measured). Refit on runs at this N first."
            % (n_shards, model["n_min"], model["n_max"]))


def sum_warning(model, sums):
    """None when every shard's weight sum is inside the fitted sums (+- SUM_SLACK) or the model has no sum range, else the warning text."""
    if "sum_min" not in model or not sums:
        return None
    lo, hi = model["sum_min"] * (1 - SUM_SLACK), model["sum_max"] * (1 + SUM_SLACK)
    out = [s for s in sums if s < lo or s > hi]
    if not out:
        return None
    return ("WARNING shard-model: SUM RANGE: %d of %d shards carry a weight sum outside %.0f..%.0f s (the fitted sums %d..%d s, +-%d%%; plan sums %.0f..%.0f s); "
            "the linear fit is not a measurement there (the 16-shard sums 110-374 s against a fit on 100-190 s measured 244 s, not the predicted 108 s). Refit on runs "
            "with these sums first." % (len(out), len(sums), lo, hi, model["sum_min"], model["sum_max"], SUM_SLACK * 100, min(sums), max(sums)))


def reweigh_date(weights_path):
    """The UTC day of the newest commit that touched the weights file (git log), or None when git cannot say (not a repo, shallow clone, no history)."""
    d, f = os.path.split(os.path.abspath(weights_path))
    try:
        if subprocess.run(["git", "-C", d, "rev-parse", "--is-shallow-repository"], capture_output=True, text=True).stdout.strip() != "false":
            return None
        r = subprocess.run(["git", "-C", d, "log", "-1", "--format=%ct", "--", f], capture_output=True, text=True)
        if r.returncode != 0 or not r.stdout.strip().isdigit():
            return None
        return datetime.datetime.fromtimestamp(int(r.stdout.strip()), datetime.timezone.utc).strftime("%Y-%m-%d")
    except OSError:
        return None


def stale_warning(model, reweighed):
    """None unless the fit is stamped and the weights were changed on a later day than the fit (the weights the fit used are no longer the weights the plan uses).
    Not spelled WARNING on purpose: it fires on a day-to-day basis whenever a suite is (re)weighed, and must not read as a range violation."""
    if "fitted" not in model or not reweighed or reweighed <= model["fitted"]:
        return None
    return ("WARN shard-model: STALE FIT: the model was fitted on %s but selftest-weights.tsv was reweighed on %s; the coefficients were fitted on other weights. "
            "Refit (make shard-model-fit ARGS=\"--write --holdout\")." % (model["fitted"], reweighed))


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


def read_weights(path, strict=True):
    if strict:  # the weights file: the ONE shared rule. weights-validate.py when it sits beside this script, else the VERBATIM copy above (a lone copy of this script); never a laxer reader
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
    w = {}
    try:
        lines = open(path, encoding="utf-8").read().splitlines()
    except OSError as e:
        die("cannot read %s: %s" % (path, e))
    for raw in lines:
        if not raw.strip() or raw.lstrip().startswith("#"):
            continue
        f = raw.split("\t")
        if len(f) < 2 or (strict and len(f) != 2):
            die("%s: malformed row: %r" % (path, raw))
        w[f[0]] = float(f[1])
    return w


def predict_one(model, ws):
    """ws: the weights of one shard's suites. The model, nothing else."""
    if not ws:
        return model["c"]
    return model["a"] * sum(ws) + model["b"] * max(ws) + model["c"]


def shard_floor(model, ws):
    """A shard cannot finish before its sum / POOL (its suites run POOL at a time) plus the fixed overhead. The longest suite is the model's own b term."""
    if not ws:
        return model["c"]
    return sum(ws) / POOL + model["c"]


def run_floor(preds, slots=RUNNER_CAP):
    """-> (floor, queue, phase, granted): the shard phase of one run on `slots` runner slots.
    floor = max(total predicted work / slots actually granted, longest shard) (Graham: no schedule is shorter);
    queue = the longest wait before a shard starts when the shards run FIFO in plan order on the granted slots (0 while N <= slots);
    phase = the end of the last shard in that FIFO schedule (>= floor)."""
    import heapq
    granted = max(1, min(int(slots), len(preds)))
    floor = max(sum(preds) / granted, max(preds))
    free, queue, end = [0.0] * granted, 0.0, 0.0
    for p in preds:
        t = heapq.heappop(free)
        queue = max(queue, t)
        end = max(end, t + p)
        heapq.heappush(free, t + p)
    return floor, queue, max(floor, end), granted


def solve(rows, ys):
    """Least squares for y = x0*a + x1*b + 1*c by the normal equations (3x3, Gauss-Jordan with pivoting)."""
    n = 3
    m = [[0.0] * (n + 1) for _ in range(n)]
    for r, y in zip(rows, ys):
        v = [r[0], r[1], 1.0]
        for i in range(n):
            for j in range(n):
                m[i][j] += v[i] * v[j]
            m[i][n] += v[i] * y
    for i in range(n):
        p = max(range(i, n), key=lambda k: abs(m[k][i]))
        if abs(m[p][i]) < 1e-9:
            die("the data does not determine the model (singular: need shards of different size and tail)")
        m[i], m[p] = m[p], m[i]
        d = m[i][i]
        m[i] = [x / d for x in m[i]]
        for k in range(n):
            if k != i:
                f = m[k][i]
                m[k] = [x - f * y for x, y in zip(m[k], m[i])]
    return m[0][n], m[1][n], m[2][n]


def pct(xs, q):
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(round(q * (len(xs) - 1) + 1e-9)))]


def ts(s):
    return datetime.datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ").timestamp()


def load_run(d):
    """-> {shard: (wall_seconds, {suite: seconds})} of one run directory."""
    walls = {}
    try:
        for line in open(os.path.join(d, "jobs.jsonl"), encoding="utf-8"):
            line = line.strip()
            if line:
                j = json.loads(line)
                walls[int(j["n"].split()[-1].rstrip(")"))] = ts(j["c"]) - ts(j["s"])
    except (OSError, ValueError, KeyError) as e:
        die("cannot read %s/jobs.jsonl: %s" % (d, e))
    out = {}
    for fn in sorted(os.listdir(d)):
        if fn.startswith("results-") and fn.endswith(".tsv"):
            sh = int(fn[len("results-"):-len(".tsv")])
            su = {}
            for raw in open(os.path.join(d, fn), encoding="utf-8", errors="replace"):
                f = raw.rstrip("\n").split("\t")
                if len(f) == 14 and f[0] == "v3" and f[3] == "0" and f[4].isdigit() and f[1].startswith("selftest:"):
                    su[f[1][len("selftest:"):]] = max(su.get(f[1][9:], 0.0), int(f[4]) / 1000.0)
            if sh in walls and su:
                out[sh] = (walls[sh], su)
    return out


def load_runs(root):
    try:
        names = sorted(os.listdir(root))
    except OSError as e:
        die("cannot read %s: %s" % (root, e))
    runs = [(n, load_run(os.path.join(root, n))) for n in names if os.path.isdir(os.path.join(root, n))]
    runs = [r for r in runs if r[1]]
    if len(runs) < 2:
        die("need at least 2 runs under %s (have %d)" % (root, len(runs)))
    return runs


def medians(runs):
    seen = {}
    for _, shards in runs:
        for _, su in shards.values():
            for k, v in su.items():
                seen.setdefault(k, []).append(v)
    return {k: statistics.median(v) for k, v in seen.items()}


def samples(runs, w):
    xs, ys = [], []
    for _, shards in runs:
        for wall, su in shards.values():
            ws = [w[s] for s in su if s in w]
            xs.append((sum(ws), max(ws)))
            ys.append(wall)
    return xs, ys


def fit(runs):
    w = medians(runs)
    xs, ys = samples(runs, w)
    a, b, c = solve(xs, ys)
    if a < A_FLOOR:
        # The sum term is weak next to the tail (a held-out check found M + c as good as S, M, c) and a fit may push it negative: that is noise, and
        # a packer reading it would stack every small suite into one bin. Pin it at the floor (still a tie-break for the packer), refit b and c.
        a = A_FLOOR
        n = float(len(xs))
        my = sum(y - a * x[0] for x, y in zip(xs, ys)) / n
        mm = sum(x[1] for x in xs) / n
        sxx = sum((x[1] - mm) ** 2 for x in xs)
        b = sum((x[1] - mm) * (y - a * x[0] - my) for x, y in zip(xs, ys)) / sxx
        c = my - b * mm
    return {"a": a, "b": b, "c": c}, w, xs, ys


def errors(model, xs, ys):
    return [abs(model["a"] * s + model["b"] * m + model["c"] - y) for (s, m), y in zip(xs, ys)]


def cmd_fit(argv):
    hold, write, rest = 0, None, []
    it = iter(argv)
    for x in it:
        if x == "--holdout":
            hold = int(next(it, "0"))
        elif x == "--write":
            write = next(it, None)
        else:
            rest.append(x)
    if len(rest) != 1:
        die("fit DIR [--holdout K] [--write FILE]")
    runs = load_runs(rest[0])
    train, test = (runs[:-hold], runs[-hold:]) if hold else (runs, [])
    if len(train) < 1 or (hold and not test):
        die("not enough runs for --holdout %d" % hold)
    m, w, xs, ys = fit(train)
    e = errors(m, xs, ys)
    m["err_p90"], m["err_max"], m["n"] = pct(e, 0.9), max(e), float(len(e))
    counts = [len(sh) for _, sh in train]
    m["n_min"], m["n_max"] = float(min(counts)), float(max(counts))
    m["sum_min"], m["sum_max"] = float(int(min(x[0] for x in xs))), float(int(max(x[0] for x in xs)) + 1)
    m["fitted"] = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d")
    print("fitted on shard counts %d..%d, weight sums %d..%d s, on %s" % (min(counts), max(counts), m["sum_min"], m["sum_max"], m["fitted"]))
    print("fit on %d runs, %d shard-samples: a=%.4f b=%.4f c=%.2f" % (len(train), len(e), m["a"], m["b"], m["c"]))
    print("in-sample abs error: mean %.1f s, p90 %.1f s, max %.1f s" % (statistics.mean(e), m["err_p90"], m["err_max"]))
    if test:
        tx, ty = samples(test, w)  # the weights stay the TRAINING medians: the test run is unseen in every respect
        te = errors(m, tx, ty)
        pm = [m["a"] * s + m["b"] * mm + m["c"] for s, mm in tx]
        print("HELD-OUT %d run(s): abs error mean %.1f s, p90 %.1f s, max %.1f s; predicted max %.0f vs measured max %.0f; predicted p90 %.0f vs measured p90 %.0f"
              % (len(test), statistics.mean(te), pct(te, 0.9), max(te), max(pm), max(ty), pct(pm, 0.9), pct(ty, 0.9)))
    if write:
        m["budget"] = read_kv(MODEL)["budget"] if os.path.exists(MODEL) else 110.0
        write_model(write, m)
        print("wrote " + write)
    return 0


HEADER = """# Shard wall-time model (scripts/shard-model.py; refit with `make shard-model-fit`): ONE model, used by the planner's prediction
#   shard_wall = a * sum(weights) + b * max(weight) + c     (seconds; the CI job's wall, queue wait excluded)
# a,b,c fitted by least squares over the last N green master runs' shard jobs (weights = per-suite medians of those runs);
# err_p90 / err_max = the absolute residual (s) of the fit, n = shard-samples. budget = the job-wall bar (s): `check` fails when
# a shard's predicted wall is over it without a time-budget row to explain it (err_p90 is reported beside it).
# `# fitted-shards: MIN..MAX` = the range of shard counts N the fit saw: `predict` / `check` warn (--strict: refuse) outside it, because a fit in one regime
# does not hold in another (p305: a at 32 shards 0.13, at 16 shards 0.32 per second of weight).
# `# fitted-sum: MIN..MAX` = the range of per-shard weight SUMS (s) the fit saw: a plan whose shards carry sums outside it (+-25%) warns (--strict: refuses)
# even at an in-range N. `# fitted: YYYY-MM-DD` = the UTC day of the fit: `predict` / `check` print WARN ... STALE FIT when selftest-weights.tsv was reweighed
# (git log) on a later day, because the coefficients were fitted on other weights.
"""


def write_model(path, m):
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(HEADER)
        if "n_min" in m:
            fh.write("# fitted-shards: %d..%d\n" % (m["n_min"], m["n_max"]))
        if "sum_min" in m:
            fh.write("# fitted-sum: %d..%d\n" % (m["sum_min"], m["sum_max"]))
        if "fitted" in m:
            fh.write("# fitted: %s\n" % m["fitted"])
        for k in KEYS:
            fh.write("%s\t%s\n" % (k, ("%d" % m[k]) if k in ("n", "budget") else ("%.4f" % m[k])))


def gh(args, binary=False):
    r = subprocess.run(["gh", "api"] + args, capture_output=True)
    if r.returncode != 0:
        die("gh api %s failed: %s" % (args[0], r.stderr.decode()[:200]))
    return r.stdout if binary else r.stdout.decode()


def cmd_fetch(argv):
    import zipfile
    n, repo, rest = 10, None, []
    it = iter(argv)
    for x in it:
        if x == "--runs":
            n = int(next(it, "10"))
        elif x == "--repo":
            repo = next(it, None)
        else:
            rest.append(x)
    if len(rest) != 1:
        die("fetch DIR [--runs N] [--repo O/R]")
    if not repo:
        repo = subprocess.run(["gh", "repo", "view", "--json", "nameWithOwner", "--jq", ".nameWithOwner"], capture_output=True, text=True).stdout.strip()
    if not repo:
        die("no repo (pass --repo)")
    ids = gh(["repos/%s/actions/runs?branch=master&status=success&event=push&per_page=%d" % (repo, n), "--jq", ".workflow_runs[].id"]).split()
    for rid in ids[:n]:
        d = os.path.join(rest[0], str(rid))
        if os.path.isfile(os.path.join(d, ".done")):
            continue  # a finished run never changes
        os.makedirs(d, exist_ok=True)
        jq = '.jobs[]|select(.name|startswith("selftests (shard"))|{n:.name,s:.started_at,c:.completed_at}'
        open(os.path.join(d, "jobs.jsonl"), "w").write(gh(["repos/%s/actions/runs/%s/jobs?per_page=100" % (repo, rid), "--paginate", "--jq", jq]))
        arts = json.loads(gh(["repos/%s/actions/runs/%s/artifacts?per_page=100" % (repo, rid)]))["artifacts"]
        for a in arts:
            if a["name"].startswith("shard-") and not a["expired"]:
                z = zipfile.ZipFile(io.BytesIO(gh(["repos/%s/actions/artifacts/%d/zip" % (repo, a["id"])], True)))
                if "results.tsv" in z.namelist():
                    open(os.path.join(d, "results-%s.tsv" % a["name"][len("shard-"):]), "wb").write(z.read("results.tsv"))
        open(os.path.join(d, ".done"), "w").write("")
    return 0


def cmd_fit_live(argv):
    cache = os.path.join(os.environ.get("XDG_CACHE_HOME") or os.path.join(os.path.expanduser("~"), ".cache"), "shard-model")
    runs = "10"
    if "--runs" in argv:
        runs = argv[argv.index("--runs") + 1]
    cmd_fetch([cache, "--runs", runs])
    return cmd_fit([cache] + (["--write", MODEL] if "--write" in argv else []) + (["--holdout", "1"] if "--holdout" in argv else []))


def parse_plan(path):
    bins = {}
    try:
        for raw in (sys.stdin if path == "-" else open(path, encoding="utf-8")):
            f = raw.rstrip("\n").split("\t")
            if len(f) == 2 and f[0].isdigit():
                bins.setdefault(int(f[0]), []).append(f[1])
    except OSError as e:
        die("cannot read plan %s: %s" % (path, e))
    if not bins:
        die("empty plan %s" % path)
    return bins


def summarise(argv):
    wf, mf, df, rest, strict, slots, rwd = WEIGHTS, MODEL, DEBT, [], False, RUNNER_CAP, None
    it = iter(argv)
    for x in it:
        if x == "--strict":
            strict = True
        elif x == "--run":
            pass  # read by cmd_predict: print the `run` line
        elif x == "--debt":
            df = next(it, df)
        elif x == "--weights":
            wf = next(it, wf)
        elif x == "--model":
            mf = next(it, mf)
        elif x == "--slots":
            slots = int(next(it, str(slots)))
        elif x == "--reweigh-date":
            rwd = next(it, rwd)
        else:
            rest.append(x)
    if len(rest) != 1:
        die("PLAN is required")
    model, w, bins = read_kv(mf), read_weights(wf), parse_plan(rest[0])
    warn = range_warning(model, len(bins))
    if warn:
        print(warn, file=sys.stderr)
        if strict:
            die("--strict: refusing to predict outside the fitted range of N")
    for s in bins.values():
        for x in s:
            if x not in w:
                die("no weight for %s" % x)
    swarn = sum_warning(model, [sum(w[x] for x in bins[i]) for i in sorted(bins)])
    if swarn:
        print(swarn, file=sys.stderr)
        if strict:
            die("--strict: refusing to predict outside the fitted weight sums")
    stale = stale_warning(model, rwd or reweigh_date(wf))
    if stale:
        print(stale, file=sys.stderr)
    debt = set(k for k in read_weights(df, strict=False) if k not in ("*gate", "*suite")) if os.path.exists(df) else set()
    rows, preds = [], []
    for i in sorted(bins):
        miss = [s for s in bins[i] if s not in w]
        if miss:
            die("no weight for %s" % miss[0])
        ws = [w[s] for s in bins[i]]
        p = max(predict_one(model, ws), shard_floor(model, ws))
        rows.append((i, sum(ws), max(ws), p, sorted(set(bins[i]) & debt)))
        preds.append(p)
    return model, rows, preds, run_floor(preds, slots)


def cmd_predict(argv):
    model, rows, preds, run = summarise(argv)
    for i, s, m, p, _ in rows:
        print("%d\t%.0f\t%.0f\t%.1f" % (i, s, m, p))
    if "--run" in argv:
        print("run\tfloor\t%.1f\tqueue\t%.1f\tphase\t%.1f\tslots\t%d" % run)
    print("max\t%.1f\tp90\t%.1f\tbudget\t%d\terr_p90\t%.1f" % (max(preds), pct(preds, 0.9), model["budget"], model["err_p90"]))
    return 0


def cmd_check(argv):
    """A shard whose PREDICTED wall is over the budget is a finding, unless it holds a suite with a row in time-budget.tsv: that suite's
    own debt is already visible there and no packing can lower the shard under it (reported as DEBT, not hidden)."""
    model, rows, preds, run = summarise(argv)
    over = [r for r in rows if r[3] > model["budget"]]
    bad = [r for r in over if not r[4]]
    for r in over:
        print("%s shard %d: predicted %.0f s > budget %d s (sum %.0f, longest suite %.0f; fit error p90 %.0f s)%s"
              % ("FAIL" if not r[4] else "DEBT", r[0], r[3], model["budget"], r[1], r[2], model["err_p90"], "" if not r[4] else " -- holds " + ", ".join(r[4])))
    if bad:
        return 1
    print("ok: largest predicted shard %.0f s, p90 %.0f s, %d of %d shards over %d s are time-budget debt (fit error p90 %.0f s)"
          % (max(preds), pct(preds, 0.9), len(over), len(rows), model["budget"], model["err_p90"]))
    return 0


def main(argv):
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__)
        return 0 if argv else 2
    cmds = {"fit": cmd_fit, "fetch": cmd_fetch, "fit-live": cmd_fit_live, "predict": cmd_predict, "check": cmd_check}
    if argv[0] not in cmds:
        die("unknown command %s" % argv[0])
    return cmds[argv[0]](argv[1:])


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
