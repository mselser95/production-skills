#!/usr/bin/env python3
# provenance: candidate; ttl: 2027-06-01; pinning: true
"""ci-wall-trend.py -- per-day trend of the master pr.yaml CI wall, appended to benchmarks/ci-wall-trend.tsv.

usage: ci-wall-trend.py [--days N] [--out FILE] [--repo O/R] [--fixture FILE] [--cache DIR] [--today YYYY-MM-DD]      (make ci-wall-trend DAYS=N)
Reads `gh run list --workflow pr.yaml --branch master` (databaseId, headSha, createdAt, updatedAt, conclusion, attempt) for the
N complete UTC days before today, and `gh api repos/R/actions/runs/<id>/jobs` for the job timings. One row per UTC day (the day of
the run's createdAt), APPENDED to FILE; a day already in FILE is never recomputed or rewritten (idempotent, append-only), and today
is never written (a partial day). Columns:
  day runs green green_pct reruns red_transient red_other cancelled wall_med_s wall_p90_s shardmax_med_s shardmax_p90_s queue_med_s
  runs          runs created that day; green = conclusion success; reruns = runs whose attempt > 1
  red_*         conclusion failure, split by the log of the failing jobs: red_transient when EVERY failed job's log matches a
                TRANSIENT signature below, else red_other; cancelled = conclusion cancelled; a run with another or no conclusion
                counts in runs only
  wall_*        updatedAt - createdAt of the run (a re-run attempt extends it: it is the run's whole life)
  shardmax_*    per run the longest `selftests (shard N)` job (completed_at - started_at), then median / p90 over the runs
  queue_med_s   median over every job of the day of started_at - created_at
median = statistics.median; p90 = NEAREST-RANK: sorted[ceil(0.9 * n) - 1]. An empty list prints and stores "-".
--cache DIR (default ~/.cache/ci-wall-trend): jobs per run and the error windows per failed job are kept, so a killed run restarts warm.
--fixture FILE (hermetic, no gh): {"runs":[run objects as gh prints them], "jobs":{"<id>":[job objects]}, "logs":{"<job id>":"text"}}.
Exit 0 ok, 2 usage / data error.
"""
import concurrent.futures
import json
import math
import os
import re
import statistics
import subprocess
import sys
import tempfile
import datetime

COLS = ["day", "runs", "green", "green_pct", "reruns", "red_transient", "red_other", "cancelled",
        "wall_med_s", "wall_p90_s", "shardmax_med_s", "shardmax_p90_s", "queue_med_s"]

# KNOWN TRANSIENT SIGNATURES. Conservative on purpose: a red is transient only when a signature matches inside the failing
# step's own error window (the line of an `##[error]` marker and the 15 lines before it) of EVERY failed job; an unmatched
# job, a job with no `##[error]` marker or an unreadable log makes the run red_other. Add a signature only with a log line seen in CI.
TRANSIENT = [
    ("http-5xx", re.compile(r"(?i)(HTTP/[0-9.]+ |status[ :=]+|code[ :=]+|returned |error[ :=]+)5\d\d\b"
                            r"|\b(500 Internal Server Error|502 Bad Gateway|503 Service Unavailable|504 Gateway Time-?out)")),
    ("http-429", re.compile(r"(?i)(HTTP/[0-9.]+ |status[ :=]+|code[ :=]+|returned )429\b|\b429 Too Many Requests")),
    ("io-timeout", re.compile(r"i/o timeout")),
]
# oauth 403 from auth.docker.io: both on ONE line
DOCKER_AUTH = re.compile(r"auth\.docker\.io.*\b403\b|\b403\b.*auth\.docker\.io")
WINDOW = 15


def die(msg):
    sys.stderr.write("ci-wall-trend: %s\n" % msg)
    sys.exit(2)


def gh(args):
    p = subprocess.run(["gh"] + args, capture_output=True, text=True)
    if p.returncode != 0:
        die("gh %s: %s" % (" ".join(args[:3]), p.stderr.strip()[:200]))
    return p.stdout


def ts(s):
    return datetime.datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=datetime.timezone.utc).timestamp()


def p90(xs):
    s = sorted(xs)
    return s[math.ceil(0.9 * len(s)) - 1] if s else None


def med(xs):
    return statistics.median(xs) if xs else None


def fmt(x):
    return "-" if x is None else ("%d" % round(x) if float(x).is_integer() or abs(x) >= 10 else "%.1f" % x)


def error_windows(log):
    lines = log.splitlines()
    out = []
    for i, ln in enumerate(lines):
        if "##[error]" in ln:
            out.append("\n".join(lines[max(0, i - WINDOW):i + 1]))
    return out


def is_transient_log(log):
    """True when some error window of the log matches a known transient signature."""
    for w in error_windows(log or ""):
        if any(rx.search(w) for _, rx in TRANSIENT):
            return True
        if any(DOCKER_AUTH.search(ln) for ln in w.splitlines()):
            return True
    return False


def classify_red(failed_job_ids, log_of):
    """'transient' when there is a failed job and every one of them is transient, else 'other'."""
    if not failed_job_ids:
        return "other"
    return "transient" if all(is_transient_log(log_of(j)) for j in failed_job_ids) else "other"


def day_row(day, runs, jobs_of, log_of):
    green = sum(1 for r in runs if r.get("conclusion") == "success")
    reruns = sum(1 for r in runs if (r.get("attempt") or 1) > 1)
    cancelled = sum(1 for r in runs if r.get("conclusion") == "cancelled")
    rt = ro = 0
    walls, shard_max, queue = [], [], []
    for r in runs:
        walls.append(ts(r["updatedAt"]) - ts(r["createdAt"]))
        jobs = jobs_of(r["databaseId"])
        sh = [ts(j["completed_at"]) - ts(j["started_at"]) for j in jobs
              if re.match(r"selftests \(shard \d+\)", j.get("name", "")) and j.get("started_at") and j.get("completed_at")]
        if sh:
            shard_max.append(max(sh))
        for j in jobs:
            if j.get("created_at") and j.get("started_at"):
                queue.append(ts(j["started_at"]) - ts(j["created_at"]))
        if r.get("conclusion") == "failure":
            failed = [j["id"] for j in jobs if j.get("conclusion") == "failure"]
            if classify_red(failed, log_of) == "transient":
                rt += 1
            else:
                ro += 1
    n = len(runs)
    return [day, str(n), str(green), "%.1f" % (100.0 * green / n), str(reruns), str(rt), str(ro), str(cancelled),
            fmt(med(walls)), fmt(p90(walls)), fmt(med(shard_max)), fmt(p90(shard_max)), fmt(med(queue))]


def read_rows(path):
    try:
        with open(path) as f:
            return [ln.rstrip("\n").split("\t") for ln in f if ln.strip() and not ln.startswith("#") and not ln.startswith("day\t")]
    except FileNotFoundError:
        return []


def cached(cache, name, fetch):
    """JSON-cache one finished object under CACHE/name (a finished run and its jobs never change); a missing cache dir disables it."""
    path = os.path.join(cache, name) if cache else None
    if path and os.path.exists(path):
        with open(path) as f:
            return json.load(f)
    v = fetch()
    if path:
        os.makedirs(cache, exist_ok=True)
        if os.path.islink(path):
            raise OSError("refusing to write through a symlink: %s" % path)
        fd, tmp = tempfile.mkstemp(dir=cache, prefix="." + name + ".")
        try:
            um = os.umask(0); os.umask(um); os.fchmod(fd, 0o666 & ~um)
            with os.fdopen(fd, "w") as f:
                json.dump(v, f)
            os.replace(tmp, path)
        except BaseException:
            try: os.unlink(tmp)
            except OSError: pass
            raise
    return v


def error_text(log):
    """The only part of a job log the classifier reads: the error windows (a whole log is megabytes)."""
    return "\n".join(error_windows(log or ""))


def run(days, out, repo, fixture, today, cache=None):
    since = (datetime.date.fromisoformat(today) - datetime.timedelta(days=days)).isoformat()
    existing = {r[0] for r in read_rows(out)}
    if fixture:
        fx = json.load(open(fixture))
        listing = fx["runs"]
        jobs_of = lambda rid: fx["jobs"].get(str(rid), [])
        log_of = lambda jid: fx.get("logs", {}).get(str(jid))
    else:
        listing = json.loads(gh(["run", "list", "--repo", repo, "--workflow", "pr.yaml", "--branch", "master", "--limit", "1000",
                                 "--created", ">=" + since, "--json", "databaseId,headSha,createdAt,updatedAt,conclusion,attempt"]))
        def jobs_of(rid):
            return cached(cache, "jobs-%s.json" % rid,
                          lambda: json.loads(gh(["api", "repos/%s/actions/runs/%s/jobs?per_page=100" % (repo, rid)]))["jobs"])

        def log_of(jid):
            return cached(cache, "log-%s.json" % jid, lambda: error_text(subprocess.run(
                ["gh", "api", "repos/%s/actions/jobs/%s/logs" % (repo, jid)], capture_output=True, text=True).stdout))
    by_day = {}
    for r in listing:
        d = r["createdAt"][:10]
        if since <= d < today:
            by_day.setdefault(d, []).append(r)
    if not fixture:   # warm the cache four calls at a time; the rows below read it
        todo = [r["databaseId"] for d, rs in by_day.items() if d not in existing for r in rs]
        with concurrent.futures.ThreadPoolExecutor(4) as ex:
            list(ex.map(jobs_of, todo))
    new = []
    for d in sorted(by_day):
        if d in existing:
            continue
        new.append(day_row(d, by_day[d], jobs_of, log_of))
    fresh = not _has_header(out)
    with open(out, "a") as f:
        if fresh:
            f.write("# ci-wall-trend.py: one row per UTC day of master pr.yaml runs, append-only (columns in the script header). Not a gate.\n")
            f.write("\t".join(COLS) + "\n")
        for row in new:
            f.write("\t".join(row) + "\n")
    shown = [r for r in read_rows(out) if since <= r[0] < today]
    widths = [max(len(c), *(len(r[i]) for r in shown)) if shown else len(c) for i, c in enumerate(COLS)]
    print("  ".join(c.rjust(w) for c, w in zip(COLS, widths)))
    for r in sorted(shown):
        print("  ".join(v.rjust(w) for v, w in zip(r, widths)))
    print("%d new day row(s), %d already present" % (len(new), len([d for d in by_day if d in existing])))


def _has_header(path):
    try:
        return any(ln.startswith("day\t") for ln in open(path))
    except FileNotFoundError:
        return False


def main(argv):
    o = {"--days": "7", "--out": "benchmarks/ci-wall-trend.tsv", "--repo": "mselser95/production-skills", "--fixture": None,
         "--cache": os.path.expanduser("~/.cache/ci-wall-trend"), "--today": datetime.datetime.now(datetime.timezone.utc).date().isoformat()}
    i = 0
    while i < len(argv):
        if argv[i] not in o or i + 1 >= len(argv):
            die("usage: ci-wall-trend.py [--days N] [--out FILE] [--repo O/R] [--fixture FILE] [--cache DIR] [--today YYYY-MM-DD]")
        o[argv[i]] = argv[i + 1]
        i += 2
    try:
        days = int(o["--days"])
    except ValueError:
        die("--days wants an integer")
    run(days, o["--out"], o["--repo"], o["--fixture"], o["--today"], o["--cache"])


if __name__ == "__main__":
    main(sys.argv[1:])
