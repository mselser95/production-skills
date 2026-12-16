#!/usr/bin/env python3
"""ci-verified-by.py -- which CI run vouches for a master commit, and does it vouch for THAT commit or only for a tree containing it.

Usage: python3 -I scripts/ci-verified-by.py [opts] verdict <sha>     one line: OWN-GREEN | OWN-RED | VERIFIED-BY <sha> | UNVERIFIED | PENDING
       python3 -I scripts/ci-verified-by.py [opts] measure [--days N]  coverage of the first-parent chain (see below)
       python3 -I scripts/ci-verified-by.py [opts] bisect <sha>        the suspects of a red sha and the commands that would settle them (printed, never run)

Verdicts (the workflow is pr.yaml, push events on the branch; one GitHub run per head sha, the newest attempt):
  OWN-GREEN        a run whose head IS the sha concluded success: this commit alone was green.
  OWN-RED          a run whose head IS the sha concluded failure.
  VERIFIED-BY <d>  no own verdict (the run was cancelled by a newer push, or there is none) but the run of descendant <d>, a commit
                   that contains the sha, concluded success. That proves the COMBINED tree <d>, not the sha alone: a later red cannot
                   be bisected to it with certainty.
  UNVERIFIED       no own verdict and no green descendant yet.
  PENDING          the sha's own run has not concluded.
Exit: 0 OWN-GREEN, 1 OWN-RED, 2 PENDING, 3 UNVERIFIED, 10 VERIFIED-BY (green only through a descendant), 64 usage / error.
A landing report says which of the five it is; "CI green" without it is not a claim.

measure: over the first-parent commits of --ref in the last N days (default 7): the fraction with an own concluded run (success or
failure); for each without one, the next green descendant (first-parent), the gap in commits and minutes (from the commit's own run
creation, else its commit time, to the descendant run's completion); and the red ONSETS (an own-red whose nearest older own-verdict is
green): how many had k > 1 suspects (commits since the last own-green, the culprit among them with no verdict of its own) and the
bisect runs that costs (ceil(log2 k)).
bisect: the master tips that are ancestors of <sha>, newer than the newest OWN-GREEN ancestor, and have no own verdict (cancelled while
pending, or no run): one of them may be the culprit. Prints them oldest first, then one `gh workflow run pr.yaml --ref master -f sha=<tip>`
line each (the dispatch trigger of pr.yaml, its `guard` job accepts only an ancestor of master). It NEVER dispatches: a human runs the
lines, middle first (ceil(log2 k) runs). Window: 3 days before <sha>, widened to 7 and 14 while no OWN-GREEN ancestor is in it.
Env: CI_VERIFIED_BY_NOW (test hook: the ISO time measure uses as now), CI_VERIFIED_BY_REPO (owner/name; default parsed from origin), CI_VERIFIED_BY_WORKFLOW (pr.yaml). Needs `gh` and git; the chain
is `git log --first-parent <ref>` of the current directory.
"""
import json
import math
import os
import statistics
import subprocess
import sys
from datetime import datetime, timedelta, timezone

WF = os.environ.get("CI_VERIFIED_BY_WORKFLOW", "pr.yaml")
USAGE = __doc__.split("\n\n")[0]


def die(msg, rc=64):
    print("ci-verified-by: " + msg, file=sys.stderr)
    sys.exit(rc)


def parse_ts(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00"))


def git(*args):
    r = subprocess.run(["git", *args], capture_output=True, text=True)
    return r.returncode, r.stdout.strip()


def repo():
    r = os.environ.get("CI_VERIFIED_BY_REPO")
    if r:
        return r
    rc, u = git("remote", "get-url", "origin")
    if rc != 0:
        die("no CI_VERIFIED_BY_REPO and no git origin")
    u = u[:-4] if u.endswith(".git") else u
    for sep in ("github.com:", "github.com/"):
        if sep in u:
            return u.split(sep, 1)[1]
    die("cannot parse the origin url")


def fetch_runs(branch, since):
    """Every push run of the workflow on the branch created on or after `since` (a date). Newest first."""
    path = ("repos/%s/actions/workflows/%s/runs?branch=%s&event=push&per_page=100&created=>=%s"
            % (repo(), WF, branch, since))
    r = subprocess.run(["gh", "api", "--paginate", path, "--jq", ".workflow_runs[]"], capture_output=True, text=True)
    if r.returncode != 0:
        die("gh api failed: " + r.stderr.strip()[:200])
    return [json.loads(line) for line in r.stdout.splitlines() if line.strip()]


def chain(ref):
    """First-parent commits of ref, newest first: [(sha, committer datetime)]."""
    rc, out = git("log", "--first-parent", "--format=%H %cI", ref)
    if rc != 0:
        die("git log %s failed" % ref)
    return [(a.split()[0], parse_ts(a.split()[1])) for a in out.splitlines() if a.strip()]


def own_state(runs, sha):
    """('green'|'red'|'pending'|None, run). The newest run with a success/failure conclusion wins; else a live run is pending."""
    mine = sorted((r for r in runs if r["head_sha"] == sha), key=lambda r: r["created_at"], reverse=True)  # MUT:oldest
    for r in mine:
        if r.get("status") == "completed" and r.get("conclusion") in ("success", "failure"):  # MUT:cancelledown
            return ("green" if r["conclusion"] == "success" else "red"), r
    for r in mine:
        if r.get("status") != "completed":  # MUT:nopending
            return "pending", r
    return None, (mine[0] if mine else None)


def contains(anc, desc):
    return anc == desc or git("merge-base", "--is-ancestor", anc, desc)[0] == 0


def verdict(runs, sha):
    state, _ = own_state(runs, sha)
    if state == "green":
        return "OWN-GREEN", None
    if state == "red":
        return "OWN-RED", None
    if state == "pending":
        return "PENDING", None
    greens = sorted((r for r in runs if r.get("status") == "completed" and r.get("conclusion") == "success"  # MUT:anyconclusion
                     and r["head_sha"] != sha), key=lambda r: r["created_at"])
    for r in greens:
        if contains(sha, r["head_sha"]):  # MUT:nocontain
            return "VERIFIED-BY", r["head_sha"]
    return "UNVERIFIED", None


def suspects(runs, sha):
    """[(tip sha, 'cancelled'|'no run'|'pending')] oldest first, and whether an own-green ancestor bounded the list."""
    order = [t for t, _ in reversed(tips(runs))]  # oldest first
    greens = [t for t in order if t != sha and own_state(runs, t)[0] == "green" and contains(t, sha)]
    out = []
    for t in order:
        if t == sha:
            continue
        if not contains(t, sha):  # MUT:bisectanc
            continue
        if any(contains(t, g) for g in greens):  # MUT:bisectgreen
            continue  # at or below an own-green ancestor: verified by its own run
        st, run = own_state(runs, t)
        if st in ("green", "red"):  # MUT:bisectown
            continue
        out.append((t, st or ("cancelled" if run else "no run")))
    return out, bool(greens)


def bisect_report(sha, runs, bounded):
    sus, _ = suspects(runs, sha)
    st, _ = own_state(runs, sha)
    out = ["bisect %s: own state %s; %d unverified master tip(s) since the last OWN-GREEN ancestor%s"
           % (sha, st or "none", len(sus), "" if bounded else " (NO OWN-GREEN ancestor in the window: every unverified tip in it)")]
    out += ["  %s  %s" % (t, why) for t, why in sus]
    if sus:
        out.append("# printed, not run (a human dispatches; middle first, %d run(s) at most):" % math.ceil(math.log2(len(sus) + 1)))
        out += ["gh workflow run %s --ref master -f sha=%s" % (WF, t) for t, _ in sus]
    return "\n".join(out)


EXIT = {"OWN-GREEN": 0, "OWN-RED": 1, "PENDING": 2, "UNVERIFIED": 3, "VERIFIED-BY": 10}


def measure(commits, runs, now, days):
    """commits newest first. Returns a dict of the numbers."""
    cut = now - timedelta(days=days)
    win = [c for c in commits if c[1] >= cut]
    old_first = list(reversed(commits))  # oldest first, whole history, so a window's first commit still sees its past
    idx = {sha: i for i, (sha, _) in enumerate(old_first)}
    states = {sha: own_state(runs, sha) for sha, _ in old_first}
    own = [c for c in win if states[c[0]][0] in ("green", "red")]
    nown = len(win) - len(own)
    gaps = []
    unver = 0
    for sha, ts in win:
        st, run = states[sha]
        if st in ("green", "red"):
            continue
        t0 = parse_ts(run["created_at"]) if run else ts
        found = None
        for j in range(idx[sha] + 1, len(old_first)):
            dsha = old_first[j][0]
            s2, r2 = states[dsha]
            if s2 == "green":
                found = (j - idx[sha], (parse_ts(r2["updated_at"]) - t0).total_seconds() / 60.0)
                break
        if found:
            gaps.append(found)
        else:
            unver += 1
    onsets = []
    for sha, ts in win:
        st, _ = states[sha]
        if st != "red":
            continue
        k = 1
        j = idx[sha] - 1
        prev = None
        while j >= 0:
            s2 = states[old_first[j][0]][0]
            if s2 in ("green", "red"):
                prev = s2
                break
            k += 1
            j -= 1
        if prev == "red":  # MUT:inherited
            continue  # inherited red, not an onset
        onsets.append(k)
    return {
        "commits": len(win), "own": len(own), "own_green": sum(1 for c in win if states[c[0]][0] == "green"),
        "own_red": sum(1 for c in win if states[c[0]][0] == "red"), "no_own": nown,
        "no_run": sum(1 for c in win if states[c[0]][1] is None),
        "cancelled": sum(1 for c in win if states[c[0]][0] is None and states[c[0]][1] is not None), "unverified": unver,
        "gaps": gaps, "onsets": onsets,
    }


def tips(runs):
    """The master tips as pushed: one per distinct run head, stamped with its first run's creation, newest first. A lander merges
    master before pushing, so each push is a fast-forward and the tips are totally ordered by creation; the first-parent chain is NOT
    that order (a landing's first parent is its own side, the previous tip is the second parent)."""
    first = {}
    for r in runs:
        t = parse_ts(r["created_at"])
        if r["head_sha"] not in first or t < first[r["head_sha"]]:
            first[r["head_sha"]] = t
    return sorted(first.items(), key=lambda kv: kv[1], reverse=True)


def report(m, days, unit="first-parent commits"):
    out = []
    n = m["commits"]
    pct = lambda a, b: "%.1f%%" % (100.0 * a / b) if b else "n/a"
    out.append("window: last %d days, %d %s" % (days, n, unit))
    out.append("own concluded run: %d (%s); own-green %d, own-red %d" % (m["own"], pct(m["own"], n), m["own_green"], m["own_red"]))
    out.append("no own verdict: %d (%s); of which cancelled %d, no run at all %d; still without a green descendant: %d"
               % (m["no_own"], pct(m["no_own"], n), m["cancelled"], m["no_run"], m["unverified"]))
    g = m["gaps"]
    if g:
        cs = sorted(x[0] for x in g)
        ms = sorted(x[1] for x in g)
        p90 = lambda v: v[min(len(v) - 1, math.ceil(0.9 * len(v)) - 1)]
        out.append("gap to next green descendant: commits median %.1f p90 %d max %d; minutes median %.1f p90 %.1f max %.1f (n=%d)"
                   % (statistics.median(cs), p90(cs), cs[-1], statistics.median(ms), p90(ms), ms[-1], len(g)))
    o = m["onsets"]
    amb = [k for k in o if k > 1]
    out.append("red onsets: %d; with k>1 suspects (culprit had no own verdict among them): %d; max k %d; extra bisect runs sum ceil(log2 k) = %d"
               % (len(o), len(amb), max(o) if o else 0, sum(math.ceil(math.log2(k)) for k in amb)))
    return "\n".join(out)


def main(argv):
    ref = "origin/master"
    branch = "master"
    a = list(argv)
    while a and a[0].startswith("--"):
        o = a.pop(0)
        if o in ("--ref", "--branch") and a:
            v = a.pop(0)
            if o == "--ref":
                ref = v
            else:
                branch = v
        else:
            die(USAGE)
    if not a:
        die(USAGE)
    cmd = a.pop(0)
    if cmd == "verdict":
        if len(a) != 1:
            die(USAGE)
        rc, full = git("rev-parse", "--verify", a[0] + "^{commit}")
        if rc != 0:
            die("unknown commit " + a[0])
        rc, cd = git("log", "-1", "--format=%cI", full)
        since = (parse_ts(cd) - timedelta(days=1)).strftime("%Y-%m-%d")
        v, by = verdict(fetch_runs(branch, since), full)
        print(v + (" " + by if by else ""))
        sys.exit(EXIT[v])
    if cmd == "bisect":
        if len(a) != 1:
            die(USAGE)
        rc, full = git("rev-parse", "--verify", a[0] + "^{commit}")
        if rc != 0:
            die("unknown commit " + a[0])
        rc, cd = git("log", "-1", "--format=%cI", full)
        for days in (3, 7, 14):
            runs = fetch_runs(branch, (parse_ts(cd) - timedelta(days=days)).strftime("%Y-%m-%d"))
            sus, bounded = suspects(runs, full)
            if bounded:
                break
        print(bisect_report(full, runs, bounded))
        return
    if cmd == "measure":
        days = 7
        if a[:1] == ["--days"] and len(a) == 2 and a[1].isdigit():
            days = int(a[1])
        elif a:
            die(USAGE)
        now = parse_ts(os.environ["CI_VERIFIED_BY_NOW"]) if os.environ.get("CI_VERIFIED_BY_NOW") else datetime.now(timezone.utc)
        since = (now - timedelta(days=days + 1)).strftime("%Y-%m-%d")
        runs = fetch_runs(branch, since)
        print(report(measure(tips(runs), runs, now, days), days, "pushed master tips (one per distinct run head)"))
        print()
        print(report(measure(chain(ref), runs, now, days), days, "first-parent commits"))
        return
    die(USAGE)


if __name__ == "__main__":
    main(sys.argv[1:])
