#!/usr/bin/env python3
"""ci-duration-report.py -- which CI jobs break the owner's rule "every CI job under 2 minutes".

From the last N completed master runs of pr.yaml it prints, per job name: runs, p50, p90, max (seconds), and flags a job
whose p90 exceeds the budget (default 120 s) or whose time trends up (median of its last 10 samples vs the previous 10).
It also prints the critical path: the longest chain of jobs through the `needs:` edges of pr.yaml, with a matrix job
weighing as its slowest shard.

Cost to the GitHub API: ONE call for the run list (cached CI_DURATIONS_TTL seconds) and ONE call per run for its jobs. A
completed run never changes, so its jobs are cached on disk keyed by run id and fetched at most once, ever.

A duration is completed_at - started_at of a job that CONCLUDED success: a job that failed early or was skipped or
cancelled would drag the percentiles down for a reason that is not speed. Runs that were cancelled are not counted.

Usage: ci-duration-report.py [-n RUNS] [--budget SECONDS] [--workflow FILE] [--graph pr.yaml] [--strict] [--flagged-only] [--watch SUBSTR]... [--since-run ID] [--green-only]
       ci-duration-report.py --from-dir DIR       offline: DIR/runs.json + DIR/jobs-<run id>.json (the selftest's fixture)
Exit:  0 report printed; 3 with --strict and a job is flagged; 2 no data (an empty report is an error, never "ok");
       64 usage.
Env:   CI_STATUS_REPO (owner/name; default parsed from the origin remote), CI_DURATIONS_CACHE (default
       ~/.cache/ci-durations), CI_DURATIONS_TTL (run-list cache, default 120).
"""
import argparse
import json
import math
import os
import re
import subprocess
import sys
import time
from datetime import datetime

TREND_WINDOW = 10
TREND_RATIO = 1.10   # the recent median is >10% above the previous one ...
TREND_MIN_DELTA = 5  # ... and by at least this many seconds (noise floor)


def pct(sorted_vals, q):
    """Nearest-rank percentile: the smallest value with at least q of the samples at or below it."""
    n = len(sorted_vals)
    k = max(1, math.ceil(q * n))  # MUT:pct
    return sorted_vals[k - 1]


def ts(s):
    return datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ").timestamp()


def job_seconds(job):
    if job.get("conclusion") != "success" or not job.get("started_at") or not job.get("completed_at"):  # MUT:success
        return None
    return max(0.0, ts(job["completed_at"]) - ts(job["started_at"]))


def trend(samples):
    """samples: durations oldest first. Returns (flag, recent median, previous median); flag is None when there are too few."""
    if len(samples) < 2 * TREND_WINDOW:
        return None, None, None
    recent = samples[-TREND_WINDOW:]
    prev = samples[-2 * TREND_WINDOW:-TREND_WINDOW]
    rm, pm = pct(sorted(recent), 0.5), pct(sorted(prev), 0.5)  # medians: a cache hit/miss job is bimodal and a mean chases the mix
    up = rm > pm * TREND_RATIO and rm - pm >= TREND_MIN_DELTA  # MUT:trend
    return up, rm, pm


def stats(per_job, budget):
    """per_job: name -> durations oldest first. Returns rows sorted by p90 descending."""
    rows = []
    for name, xs in per_job.items():
        s = sorted(xs)
        up, rm, pm = trend(xs)
        p90 = pct(s, 0.90)
        rows.append({"job": name, "runs": len(xs), "p50": pct(s, 0.50), "p90": p90, "max": s[-1],
                     "over": p90 > budget,  # MUT:budget
                     "up": up, "recent": rm, "prev": pm})
    rows.sort(key=lambda r: (-r["p90"], r["job"]))
    return rows


def parse_graph(text):
    """pr.yaml -> {key: {"needs": [...], "name": template or None}} (stdlib: top-level job keys under `jobs:`)."""
    jobs, in_jobs, cur = {}, False, None
    lines = text.splitlines()
    i = 0
    while i < len(lines):
        ln = lines[i]
        i += 1
        if re.match(r"^jobs:\s*$", ln):
            in_jobs = True
            continue
        if not in_jobs:
            continue
        if re.match(r"^\S", ln) and ln.strip() and not ln.startswith("#"):
            break  # next top-level key
        m = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", ln)
        if m:
            cur = m.group(1)
            jobs[cur] = {"needs": [], "name": None}
            continue
        if cur is None:
            continue
        m = re.match(r"^    name:\s*(.+?)\s*$", ln)
        if m:
            jobs[cur]["name"] = m.group(1).strip("'\"")
            continue
        m = re.match(r"^    needs:\s*(.*?)\s*$", ln)
        if m:
            v = m.group(1)
            if v.startswith("["):
                jobs[cur]["needs"] = [x.strip() for x in v.strip("[]").split(",") if x.strip()]
            elif v:
                jobs[cur]["needs"] = [v]
            else:
                while i < len(lines) and re.match(r"^      - ", lines[i]):
                    jobs[cur]["needs"].append(lines[i].split("-", 1)[1].strip())
                    i += 1
    return jobs


def name_matcher(key, tmpl):
    t = tmpl if tmpl else key
    parts = re.split(r"\$\{\{.*?\}\}", t)
    # a matrix job whose name has no ${{ }} expression is reported by GitHub as "<name> (<matrix values>)"
    suffix = "" if len(parts) > 1 else r"(?: \(.+\))?"  # MUT:suffix
    return re.compile("^" + ".+".join(re.escape(p) for p in parts) + suffix + "$")


def critical_path(graph, durations):
    """durations: key -> seconds (a matrix job: its slowest shard). Longest chain through needs. Returns (seconds, [keys])."""
    memo = {}

    def best(k, seen=()):
        if k in memo:
            return memo[k]
        if k in seen:
            raise ValueError("cycle in needs at " + k)
        own = durations.get(k, 0.0)
        tail = (0.0, [])
        for dep in graph[k]["needs"]:
            if dep in graph:
                cand = best(dep, seen + (k,))
                if cand[0] > tail[0]:  # MUT:critical
                    tail = cand
        memo[k] = (own + tail[0], tail[1] + [k])
        return memo[k]

    if not graph:
        return 0.0, []
    return max((best(k) for k in graph), key=lambda r: r[0])


def run_durations(jobs, graph, matchers):
    """One run's jobs -> {key: slowest successful shard in seconds}; also {name: seconds} for the table."""
    by_key, by_name = {}, {}
    for j in jobs:
        d = job_seconds(j)
        if d is None:
            continue
        by_name[j["name"]] = d
        for k, rx in matchers.items():
            if rx.match(j["name"]):
                by_key[k] = max(by_key.get(k, 0.0), d)
                break
    return by_key, by_name


# Names always listed in the flagged-only table, flagged or not: a job that sits just under the budget (db (timescale) at
# 112 s, the image-scan pair) vanished from it, so its distance to the line could not be read (2026-12-14).
WATCH = ("db (", "image-scan")


def table(rows, budget, flagged_only=False, watch=WATCH):
    shown = [r for r in rows if r["over"] or r["up"] or any(w in r["job"] for w in watch)] if flagged_only else rows  # MUT:watch
    if not shown:
        return ["(none)"]
    w = max(len(r["job"]) for r in shown)
    out = ["%-*s %5s %6s %6s %6s  %s" % (w, "job", "runs", "p50", "p90", "max", "flags")]
    for r in shown:
        fl = []
        if r["over"]:
            fl.append("OVER-BUDGET(p90>%ds)" % budget)
        if r["up"]:
            fl.append("TREND-UP(%.0fs->%.0fs)" % (r["prev"], r["recent"]))
        out.append("%-*s %5d %6.0f %6.0f %6.0f  %s" % (w, r["job"], r["runs"], r["p50"], r["p90"], r["max"], " ".join(fl)))
    return out


def report(runs, jobs_of, graph, budget, flagged_only=False, watch=WATCH):
    """runs newest first; jobs_of(run) -> job list. Returns (text, flagged count, run count used)."""
    matchers = {k: name_matcher(k, v["name"]) for k, v in graph.items()}
    per_job, per_key, cps = {}, {}, []
    for run in reversed(runs):  # oldest first, so trend windows read in time order
        by_key, by_name = run_durations(jobs_of(run), graph, matchers)
        if not by_name:
            continue
        for n, d in by_name.items():
            per_job.setdefault(n, []).append(d)
        for k, d in by_key.items():
            per_key.setdefault(k, []).append(d)
        cps.append((critical_path(graph, by_key), len(by_key) == len(graph)))
    if not per_job:
        return None, 0, 0
    # a run that lost a job (a failure upstream, a skip) has a SHORTER chain for a reason that is not speed: the critical
    # path is judged on the runs where every job of the graph ran, and falls back to all runs only when there are none
    full = [c for c, complete in cps if complete]  # MUT:complete
    basis, label = (full, "complete runs") if full else ([c for c, _ in cps], "runs (none complete: every chain is short)")
    rows = stats(per_job, budget)
    krows = stats(per_key, budget)
    out = ["PER JOB NAME" + (" (flagged only)" if flagged_only else ""), ""] + table(rows, budget, flagged_only, watch)
    out += ["", "PER WORKFLOW JOB (a matrix is its slowest shard in each run)", ""] + table(krows, budget)
    cs = sorted(c[0] for c in basis)
    out.append("")
    out.append("critical path over %d %s: p50 %.0fs, p90 %.0fs, max %.0fs" % (len(cs), label, pct(cs, 0.5), pct(cs, 0.9), cs[-1]))
    last = basis[-1]
    out.append("latest such run's chain (%.0fs): %s" % (last[0], " -> ".join(last[1])))
    flagged = sum(1 for r in rows if r["over"] or r["up"])
    return "\n".join(out), flagged, len(cps)


# ---- data sources ---------------------------------------------------------------------------------------------------

class ApiError(Exception):
    pass


class Api:
    def __init__(self, repo, cache, ttl):
        self.repo, self.cache, self.ttl, self.calls = repo, cache, ttl, 0
        os.makedirs(cache, mode=0o700, exist_ok=True)

    def get(self, path):
        self.calls += 1
        try:
            p = subprocess.run(["gh", "api", path], capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=45)
        except subprocess.TimeoutExpired:
            raise ApiError("%s: timed out" % path)
        if p.returncode != 0:
            raise ApiError("%s: %s" % (path, p.stderr.strip()[:160]))
        return json.loads(p.stdout)

    def write(self, name, obj):
        tmp = os.path.join(self.cache, ".%s.%d" % (name, os.getpid()))
        with open(tmp, "w") as f:
            json.dump(obj, f)
        os.replace(tmp, os.path.join(self.cache, name))

    def runs(self, workflow, branch, n):
        name = "runs-%s-%s-%d.json" % (workflow, branch, n)
        f = os.path.join(self.cache, name)
        if os.path.exists(f) and time.time() - os.path.getmtime(f) < self.ttl:
            return json.load(open(f))
        doc = self.get("repos/%s/actions/workflows/%s/runs?branch=%s&event=push&status=completed&per_page=%d"
                       % (self.repo, workflow, branch, min(100, n * 2)))
        self.write(name, doc)
        return doc

    def jobs(self, run_id):
        f = os.path.join(self.cache, "jobs-%d.json" % run_id)
        if os.path.exists(f):  # MUT:nocache
            return json.load(open(f))
        out, page = [], 1
        while True:
            doc = self.get("repos/%s/actions/runs/%d/jobs?per_page=100&page=%d" % (self.repo, run_id, page))
            out += doc["jobs"]
            if len(out) >= doc.get("total_count", 0) or not doc["jobs"]:
                break
            page += 1
        self.write("jobs-%d.json" % run_id, out)
        return out


def repo_from_origin():
    if os.environ.get("CI_STATUS_REPO"):
        return os.environ["CI_STATUS_REPO"]
    u = subprocess.run(["git", "remote", "get-url", "origin"], capture_output=True, text=True).stdout.strip()
    u = re.sub(r"\.git$", "", u)
    return re.sub(r"^.*github\.com[:/]", "", u)


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("-n", type=int, default=40)
    ap.add_argument("--budget", type=int, default=120)
    ap.add_argument("--workflow", default="pr.yaml")
    ap.add_argument("--branch", default="master")
    ap.add_argument("--graph", default=None, help="workflow file for the needs: edges (default .github/workflows/<workflow>)")
    ap.add_argument("--strict", action="store_true")
    ap.add_argument("--flagged-only", action="store_true", help="per-name table: only the flagged jobs")
    ap.add_argument("--watch", action="append", default=None, metavar="SUBSTR",
                    help="with --flagged-only also list jobs whose name contains SUBSTR (repeatable; default: %s)" % ", ".join(WATCH))
    ap.add_argument("--since-run", type=int, default=0, metavar="RUN_ID",
                    help="only runs whose id is >= RUN_ID (a change's own run and the ones after it: a before/after read)")
    ap.add_argument("--green-only", action="store_true", help="only runs that concluded success (a failed run lacks jobs)")
    ap.add_argument("--from-dir", default=None)
    skipped = []
    try:
        a = ap.parse_args(argv)
    except SystemExit as e:
        return 64 if e.code else 0
    if a.n < 1 or a.budget < 1:
        sys.stderr.write("ci-duration-report: -n and --budget must be positive\n")
        return 64
    gpath = a.graph or os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".github", "workflows", a.workflow)
    try:
        graph = parse_graph(open(gpath).read())
    except OSError as e:
        sys.stderr.write("ci-duration-report: cannot read the job graph: %s\n" % e)
        return 2
    if a.from_dir:
        doc = json.load(open(os.path.join(a.from_dir, "runs.json")))
        jobs_of = lambda r: json.load(open(os.path.join(a.from_dir, "jobs-%d.json" % r["id"])))
        api = None
    else:
        api = Api(repo_from_origin(), os.environ.get("CI_DURATIONS_CACHE", os.path.expanduser("~/.cache/ci-durations")),
                  int(os.environ.get("CI_DURATIONS_TTL", "120")))
        try:
            doc = api.runs(a.workflow, a.branch, a.n)
        except ApiError as e:
            sys.stderr.write("ci-duration-report: run list failed: %s\n" % e)
            return 2

        def jobs_of(r):  # a run whose jobs cannot be read is skipped and said so, never guessed; the rerun resumes from the cache
            try:
                return api.jobs(r["id"])
            except ApiError as e:
                skipped.append(r["id"])
                sys.stderr.write("ci-duration-report: skipping run %d: %s\n" % (r["id"], e))
                return []
    runs = [r for r in doc.get("workflow_runs", []) if r.get("status") == "completed"
            and r.get("conclusion") in ("success", "failure")]
    runs = [r for r in runs if r["id"] >= a.since_run]  # MUT:since
    runs = [r for r in runs if r.get("conclusion") == "success" or not a.green_only]  # MUT:green
    runs.sort(key=lambda r: r["created_at"], reverse=True)
    runs = runs[:a.n]
    if not runs:
        sys.stderr.write("ci-duration-report: no completed runs: nothing to report\n")
        return 2  # MUT:empty
    text, flagged, used = report(runs, jobs_of, graph, a.budget, a.flagged_only, tuple(a.watch) if a.watch is not None else WATCH)
    if text is None:
        sys.stderr.write("ci-duration-report: the runs carry no successful job with timings: nothing to report\n")
        return 2
    print("pr.yaml on %s: %d runs with timings (of the last %d completed), budget p90 <= %ds\n" % (a.branch, used, len(runs), a.budget))
    print(text)
    if skipped:
        print("\nSKIPPED %d run(s) the API could not read; rerun to resume from the cache" % len(skipped))
    print("\nflagged jobs: %d" % flagged)
    if api:
        sys.stderr.write("ci-duration-report: %d API call(s) this run\n" % api.calls)
    return 3 if (a.strict and flagged) else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
