#!/usr/bin/env python3
"""landing.py -- measure how work lands on master: push rate, red time, deferrals, branch latency, queueing.

Stdlib only. Two snapshot files are the whole input, so a report is reproducible offline:
  git.tsv    one line per commit, `%H<TAB>%P<TAB>%cI<TAB>%aI<TAB>%s` (git log --format, newest first)
  runs.json  `gh run list --branch master --workflow pr.yaml --json databaseId,headSha,event,status,conclusion,createdAt,startedAt,updatedAt`

Usage:
  landing.py collect --out DIR [--hours 120] [--runs 500]   write DIR/git.tsv and DIR/runs.json (one gh call)
  landing.py report  --dir DIR --now ISO [--hours 48] [--format md|json]
  landing.py selftest                                       synthetic history with known answers (exit 0 ok, 1 a case failed)

Definitions (the note notes/cycles/2026-12-14-landing-throughput.md repeats them):
  push        a pr.yaml run with event=push on master (one per git push; cancelled runs are pushes too).
  red         the newest CONCLUDED run (by updatedAt) is failure/timed_out/startup_failure. A cancelled/skipped run is neutral:
              it neither starts nor ends a red episode. Episode = [updatedAt of the first red run, updatedAt of the next success].
  branch      a name `pNNN/...` taken from `Merge ... into pNNN/...` commits; landing = createdAt of the first push run whose head
              contains the branch's NEWEST such merge; first commit = oldest author date among commits reachable from that merge
              but not from its second (master) parent.
  re-merge    every `Merge ... into B` commit of a branch beyond the first: a branch had to pull master again before it could land.
  deferred    a merge attempt (commit) dated INSIDE a red episode, on a branch whose first commit is older than the episode start and
              that landed after the episode ended: the push could not go while master was red.
"""
import argparse
import datetime as dt
import json
import math
import os
import re
import subprocess
import sys

BRANCH_RE = re.compile(r"^Merge .* into (p\d+/\S+)\s*$")
RED = {"failure", "timed_out", "startup_failure"}  # MUTATE-RED
GREEN = {"success"}
SERVICE = {"success", "failure", "timed_out"}  # MUTATE-SERVICE: runs that ran to a verdict


def ts(s):
    return dt.datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()


def iso(t):
    return dt.datetime.fromtimestamp(t, dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def pct(xs, p):
    xs = sorted(xs)
    if not xs:
        return None
    k = (len(xs) - 1) * p / 100.0
    lo, hi = math.floor(k), math.ceil(k)
    return xs[lo] + (xs[hi] - xs[lo]) * (k - lo)


def load_git(text):
    g = {}
    for line in text.splitlines():
        f = line.split("\t", 4)
        if len(f) < 5:
            continue
        g[f[0]] = {"p": f[1].split(), "ct": ts(f[2]), "at": ts(f[3]), "s": f[4]}
    return g


def load_runs(text):
    out = []
    for r in json.loads(text):
        if r.get("event") != "push":
            continue
        out.append({"sha": r["headSha"], "c": ts(r["createdAt"]), "st": ts(r["startedAt"] or r["createdAt"]),
                    "u": ts(r["updatedAt"]), "concl": r.get("conclusion") or "", "status": r.get("status", "")})
    return sorted(out, key=lambda r: r["c"])


class Graph:
    def __init__(self, g):
        self.g, self.memo = g, {}

    def anc(self, sha):
        """sha plus every ancestor present in the snapshot."""
        if sha in self.memo:
            return self.memo[sha]
        seen, stack = set(), [sha]
        while stack:
            x = stack.pop()
            if x in seen or x not in self.g:
                continue
            seen.add(x)
            stack.extend(self.g[x]["p"])
        self.memo[sha] = seen
        return seen


def red_episodes(runs, t0, t1):
    """[(start, end, open)] clipped to [t0, t1]; state = newest concluded non-neutral run by updatedAt."""
    done = sorted((r for r in runs if r["status"] == "completed"), key=lambda r: r["u"])
    eps, start = [], None
    for r in done:
        if r["concl"] in RED and start is None:
            start = r["u"]
        elif r["concl"] in GREEN and start is not None:
            eps.append((start, r["u"], False))
            start = None
    if start is not None:
        eps.append((start, t1, True))
    out = []
    for s, e, o in eps:
        if e <= t0 or s >= t1:
            continue
        out.append((max(s, t0), min(e, t1), o))
    return out


def branches(g, runs, gr):
    by = {}
    for sha, c in g.items():
        m = BRANCH_RE.match(c["s"])
        if m:
            by.setdefault(m.group(1), []).append(sha)
    res = {}
    for name, merges in by.items():
        merges.sort(key=lambda s: g[s]["ct"])
        last = merges[-1]
        p = g[last]["p"]
        side = gr.anc(p[0]) - (gr.anc(p[1]) if len(p) > 1 else set()) if p else set()
        side.add(last)
        first = min(g[s]["at"] for s in side)
        censored = any(pp not in g for s in side for pp in g[s]["p"] if pp not in gr.anc(p[1] if len(p) > 1 else last))
        land = None
        for r in runs:  # runs sorted by createdAt: the first push whose head contains the merge
            if last in gr.anc(r["sha"]):
                land = r["c"]
                break
        res[name] = {"first": first, "land": land if land is not None else g[last]["ct"], "merges": [g[s]["ct"] for s in merges],
                     "n_merges": len(merges), "censored": censored, "landed_by_run": land is not None}
    return res


def erlang_c(c, a):
    rho = a / c
    if rho >= 1:
        return 1.0
    t = a ** c / math.factorial(c) / (1 - rho)
    return t / (sum(a ** k / math.factorial(k) for k in range(c)) + t)


def queue(lam, walls):
    """lam per second, walls = service seconds (runs that reached a verdict). capacity-math.md item 9."""
    if not walls:
        return None
    n = len(walls)
    s = sum(walls) / n
    var = sum((w - s) ** 2 for w in walls) / n
    cs2 = var / (s * s) if s else 0.0
    rho = lam * s
    q = {"S": s, "S_p50": pct(walls, 50), "S_p90": pct(walls, 90), "Cs2": cs2, "rho": rho, "lam_h": lam * 3600}
    if rho < 1:
        q["Wq_mm1"] = rho / (1 - rho) * s
        q["Wq_mg1"] = q["Wq_mm1"] * (1 + cs2) / 2
        q["P_arrival_in_service"] = 1 - math.exp(-lam * s)
    for c in (2, 3):
        a = lam * s
        if a / c < 1:
            q["Wq_mmc%d" % c] = erlang_c(c, a) / (c / s - lam)
            q["rho_c%d" % c] = a / c
    return q


def analyse(g, runs, now, hours):
    t0, t1 = now - hours * 3600, now
    gr = Graph(g)
    win = [r for r in runs if t0 <= r["c"] <= t1]
    out = {"now": iso(now), "hours": hours, "window_start": iso(t0)}
    out["pushes"] = len(win)
    out["pushes_per_h"] = len(win) / hours
    hrs = {}
    for r in win:
        k = int((r["c"] - t0) // 3600)
        hrs[k] = hrs.get(k, 0) + 1
    out["pushes_per_h_peak"] = max(hrs.values()) if hrs else 0
    out["conclusions"] = {}
    for r in win:
        out["conclusions"][r["concl"] or r["status"]] = out["conclusions"].get(r["concl"] or r["status"], 0) + 1
    eps = red_episodes(runs, t0, t1)
    out["red_episodes"] = [{"start": iso(s), "end": iso(e), "open": o, "ttg_s": e - s} for s, e, o in eps]
    out["red_seconds"] = sum(e - s for s, e, _ in eps)
    out["red_share"] = out["red_seconds"] / (t1 - t0)
    closed = [e - s for s, e, o in eps if not o]
    out["ttg_p50_s"], out["ttg_p90_s"] = pct(closed, 50), pct(closed, 90)
    # red heads with a red nearest-earlier push head
    reds = [r for r in win if r["concl"] in RED]
    inherited = 0
    for r in reds:
        prior = [q for q in runs if q["sha"] != r["sha"] and q["c"] < r["c"] and q["sha"] in gr.anc(r["sha"])]
        if prior and max(prior, key=lambda q: q["c"])["concl"] in RED:
            inherited += 1
    out["red_heads"], out["red_heads_red_parent"] = len(reds), inherited
    br = branches(g, runs, gr)
    landed = {n: b for n, b in br.items() if t0 <= b["land"] <= t1}
    lat = [b["land"] - b["first"] for b in landed.values()]
    out["branches_landed"] = len(landed)
    out["branches_censored"] = sum(1 for b in landed.values() if b["censored"])
    out["branch_latency_p50_s"], out["branch_latency_p90_s"] = pct(lat, 50), pct(lat, 90)
    out["re_merges"] = sum(b["n_merges"] - 1 for b in landed.values())
    out["merges_per_branch_max"] = max((b["n_merges"] for b in landed.values()), default=0)
    dn, dc, dl, held, heldt = set(), 0, 0, set(), 0.0
    for s, e, _ in eps:
        for n, b in landed.items():
            if b["first"] < s and b["land"] >= e:
                held.add(n)
                heldt += e - s
            if b["first"] < s and b["land"] >= e:
                inside = [m for m in b["merges"] if s <= m <= e]
                if inside:
                    dn.add(n)
                    dc += len(inside)
            if s < b["land"] < e:
                dl += 1
    out["deferred_branches"], out["deferred_merge_attempts"] = len(dn), dc
    out["landed_during_red"] = dl
    out["held_across_branches"], out["held_across_branch_seconds"] = len(held), heldt
    walls = [r["u"] - r["st"] for r in win if r["status"] == "completed" and r["concl"] in SERVICE]
    out["queue"] = queue(len(win) / (t1 - t0), walls)
    peak = out["pushes_per_h_peak"]
    out["queue_peak_hour"] = queue(peak / 3600.0, walls)
    return out


def fm(x, unit="s"):
    if x is None:
        return "n/a"
    if unit == "s":
        return "%.0f s (%.1f min)" % (x, x / 60)
    return "%.2f" % x


def md(o):
    q, qp = o["queue"], o["queue_peak_hour"]
    L = ["| metric | value |", "|---|---|",
         "| window | %s .. %s (%g h) |" % (o["window_start"], o["now"], o["hours"]),
         "| pushes (push runs on master) | %d = %.2f/h mean, %d in the busiest clock hour |" % (o["pushes"], o["pushes_per_h"], o["pushes_per_h_peak"]),
         "| run conclusions | %s |" % ", ".join("%s %d" % kv for kv in sorted(o["conclusions"].items())),
         "| red episodes | %d, red %s = **%.1f%%** of the window |" % (len(o["red_episodes"]), fm(o["red_seconds"]), 100 * o["red_share"]),
         "| time-to-green per closed episode | p50 %s, p90 %s |" % (fm(o["ttg_p50_s"]), fm(o["ttg_p90_s"])),
         "| red heads with a red parent push | %d of %d |" % (o["red_heads_red_parent"], o["red_heads"]),
         "| branches landed (named pNNN/) | %d (%d censored by the snapshot start) |" % (o["branches_landed"], o["branches_censored"]),
         "| first commit -> landed, per branch | p50 %s, p90 %s |" % (fm(o["branch_latency_p50_s"]), fm(o["branch_latency_p90_s"])),
         "| re-merges of master (merge commits beyond the first, per branch) | %d (max %d merges on one branch) |" % (o["re_merges"], o["merges_per_branch_max"]),
         "| deferred while red | %d branches held across a red episode (first commit before its start, landed after its end; %.0f branch-minutes of red waited through); of them %d branches (%d merge attempts) show a merge attempt INSIDE it; %d branches landed inside one (fix pushes) |"
         % (o["held_across_branches"], o["held_across_branch_seconds"] / 60, o["deferred_branches"], o["deferred_merge_attempts"], o["landed_during_red"])]
    if q:
        L += ["| CI service time S (runs with a verdict) | mean %s, p50 %s, p90 %s, Cs^2 %.2f |" % (fm(q["S"]), fm(q["S_p50"]), fm(q["S_p90"]), q["Cs2"]),
              "| one merge-queue lane at the mean rate | lambda %.2f/h, **rho = %.2f** |" % (q["lam_h"], q["rho"])]
        if "Wq_mm1" in q:
            L += ["| wait in the queue, one lane | M/M/1 Wq %s; M/G/1 (Cs^2 measured) Wq %s; P(another arrival in one service) %.0f%% |"
                  % (fm(q["Wq_mm1"]), fm(q["Wq_mg1"]), 100 * q["P_arrival_in_service"])]
        else:
            L += ["| wait in the queue, one lane | unbounded (rho >= 1) |"]
        for c in (2, 3):
            if "Wq_mmc%d" % c in q:
                L += ["| c = %d lanes | rho %.2f, M/M/c Wq %s |" % (c, q["rho_c%d" % c], fm(q["Wq_mmc%d" % c]))]
    if qp:
        L += ["| one lane at the busiest hour (%d/h) | rho = %.2f, %s |" % (o["pushes_per_h_peak"], qp["rho"],
              ("M/M/1 Wq " + fm(qp["Wq_mm1"])) if "Wq_mm1" in qp else "unbounded (rho >= 1)")]
    return "\n".join(L)


def run(cmd, cwd=None):
    return subprocess.run(cmd, cwd=cwd, check=True, capture_output=True, text=True).stdout


def collect(a):
    os.makedirs(a.out, exist_ok=True)
    git = run(["git", "log", "origin/master", "--since=%d hours ago" % a.hours, "--format=%H%x09%P%x09%cI%x09%aI%x09%s"])
    with open(os.path.join(a.out, "git.tsv"), "w") as f:
        f.write(git)
    runs = run(["gh", "run", "list", "--branch", "master", "--workflow", "pr.yaml", "-L", str(a.runs), "--json",
                "databaseId,headSha,event,status,conclusion,createdAt,startedAt,updatedAt"])
    with open(os.path.join(a.out, "runs.json"), "w") as f:
        f.write(runs)
    print("wrote %s: %d commits, %d runs" % (a.out, git.count("\n"), len(json.loads(runs))))


# ---- selftest: synthetic history with hand-computed answers -------------------------------------------------------------
T0 = ts("2026-12-14T00:00:00Z")


def H(h):
    return T0 + h * 3600


def synth():
    c = []  # (sha, parents, ct, at, subject)
    def add(sha, par, t, subj, at=None):
        c.append("\t".join([sha, " ".join(par), iso(H(t)), iso(H(at if at is not None else t)), subj]))
    merge = "Merge remote-tracking branch 'origin/master' into "
    add("m0", [], 0, "base")
    add("a1", ["m0"], 1, "p1/a work")
    add("M1", ["a1", "m0"], 2, merge + "p1/a")
    add("b1", ["m0"], 1.5, "p2/b work")
    add("M3", ["M1"], 4, "x: a bad push")
    add("M2a", ["b1", "M3"], 4.5, merge + "p2/b")
    add("F", ["M3"], 5, "fix M3 red")
    add("M2b", ["M2a", "F"], 5.5, merge + "p2/b")
    add("y", ["M2b"], 5.6, "y: superseded push")
    add("z", ["y"], 5.7, "z")
    runs = []
    def run_(sha, created, wall, concl):
        runs.append({"headSha": sha, "event": "push", "status": "completed", "conclusion": concl, "createdAt": iso(H(created)),
                     "startedAt": iso(H(created)), "updatedAt": iso(H(created) + wall)})
    run_("M1", 2, 600, "success")
    run_("M3", 4, 600, "failure")
    run_("F", 5, 600, "success")
    run_("M2b", 5.5, 600, "success")
    run_("y", 5.6, 120, "cancelled")
    run_("z", 5.7, 600, "success")
    runs.append({"headSha": "x", "event": "pull_request", "status": "completed", "conclusion": "failure", "createdAt": iso(H(6)),
                 "startedAt": iso(H(6)), "updatedAt": iso(H(6) + 60)})  # not a push: must be ignored
    return "\n".join(c) + "\n", json.dumps(runs)


def selftest():
    git, runs = synth()
    o = analyse(load_git(git), load_runs(runs), H(10), 10)
    n = {"fail": 0, "cases": 0}
    def chk(name, got, want, tol=1e-6):
        n["cases"] += 1
        ok = abs(got - want) <= tol if isinstance(want, float) else got == want
        print("  %s %-58s want=%s got=%s" % ("ok  " if ok else "FAIL", name, want, got))
        n["fail"] += 0 if ok else 1
    chk("pushes counted, non-push events ignored", o["pushes"], 6)
    chk("pushes per hour", o["pushes_per_h"], 0.6)
    chk("one red episode (cancelled run is neutral)", len(o["red_episodes"]), 1)
    chk("red share = 3600 s of 10 h", o["red_share"], 0.1)
    chk("time to green of the episode", o["ttg_p50_s"], 3600.0)
    chk("red heads with a red parent", (o["red_heads"], o["red_heads_red_parent"]), (1, 0))
    chk("branches landed", o["branches_landed"], 2)
    chk("branch latency p50 (3600 s and 14400 s)", o["branch_latency_p50_s"], 9000.0)
    chk("branch latency p90", o["branch_latency_p90_s"], 13320.0)
    chk("re-merges (p2/b merged master twice)", o["re_merges"], 1)
    chk("deferred branches (merge attempt inside the red episode)", o["deferred_branches"], 1)
    chk("deferred merge attempts", o["deferred_merge_attempts"], 1)
    chk("held across the red episode (first before start, landed after end)", o["held_across_branches"], 1)
    chk("held-across branch-seconds", o["held_across_branch_seconds"], 3600.0)
    chk("no branch landed inside the episode", o["landed_during_red"], 0)
    chk("service time excludes the cancelled run (mean)", o["queue"]["S"], 600.0)
    chk("rho = 0.6/h x 600 s", o["queue"]["rho"], 0.1)
    chk("M/M/1 Wq = rho/(1-rho) S", o["queue"]["Wq_mm1"], 600 * 0.1 / 0.9)
    chk("M/G/1 Wq with Cs^2 = 0", o["queue"]["Wq_mg1"], 600 * 0.1 / 0.9 / 2)
    chk("erlang C, c = 1 equals rho", erlang_c(1, 0.5), 0.5)
    chk("percentile interpolates", pct([1, 2, 3, 4], 50), 2.5)
    print("%d cases, %d failed" % (n["cases"], n["fail"]))
    return 1 if n["fail"] else 0


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("collect")
    c.add_argument("--out", required=True)
    c.add_argument("--hours", type=int, default=120)
    c.add_argument("--runs", type=int, default=500)
    r = sub.add_parser("report")
    r.add_argument("--dir", required=True)
    r.add_argument("--now", required=True)
    r.add_argument("--hours", type=float, default=48)
    r.add_argument("--format", choices=["md", "json"], default="md")
    sub.add_parser("selftest")
    a = ap.parse_args()
    if a.cmd == "selftest":
        return selftest()
    if a.cmd == "collect":
        collect(a)
        return 0
    with open(os.path.join(a.dir, "git.tsv")) as f:
        g = load_git(f.read())
    with open(os.path.join(a.dir, "runs.json")) as f:
        runs = load_runs(f.read())
    o = analyse(g, runs, ts(a.now), a.hours)
    print(md(o) if a.format == "md" else json.dumps(o, indent=1, sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())
