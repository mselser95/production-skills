#!/usr/bin/env python3
"""reds.py -- postmortem table of the red episodes on master (notes/cycles/2026-12-14-master-reds-postmortem.md).

Stdlib only; reuses landing.py (same directory) for the run parser. The whole input is one snapshot directory, so the table is
reproducible offline and byte for byte:
  runs.json       gh run list --workflow pr.yaml --branch master --json databaseId,headSha,event,status,conclusion,createdAt,startedAt,updatedAt
  git.tsv         `%H<TAB>%P<TAB>%cI<TAB>%aI<TAB>%s` of every run's head (git log --no-walk)
  jobs.tsv        sha8<TAB>failed jobs joined by `;` (scripts/ci-status.sh failures <sha>, job names, `gates` dropped), one row per failed run
  plan.tsv        first_red_sha8<TAB>base8<TAB>the guard's selection for base..sha (prepush-guard.sh --plan on the PUSHED diff: merge-base with
                  the previous master push .. sha), `kind:type=name` items joined by `,`
  plan-p138.tsv   the same replayed on the in-flight p138 guard (so "reds it would have prevented" is measured, not guessed)
  classes.tsv     first_red_sha8<TAB>class<TAB>failing check<TAB>guard_key<TAB>prevented_by<TAB>note   (human judgement, one row per episode)

Usage:
  reds.py table --dir DIR --now ISO --since ISO     print the markdown tables (stdout)
  reds.py selftest                                  synthetic 3-episode history with hand-computed answers (exit 0 ok, 1 a case failed)
  reds.py proof [--dir DIR]                         selftest + the committed table.md reproduced byte for byte + the mutation "a cancelled run
                                                    counts as red" must turn the selftest RED and change the table (exit 0 all hold)

Definitions (same as landing.py): red = newest CONCLUDED run (by updatedAt) is failure/timed_out/startup_failure; cancelled and skipped are
neutral. Episode = [updatedAt of the first red run, updatedAt of the next success] (open: clipped at --now). "Push on red" = a push run
created inside an episode, excluding the run that closes it. A first red is the first red CONCLUDED run: the culprit may be an earlier push whose
own run was cancelled by a newer one (that is a limit of the data, not of the analysis).
Collection (not part of the reproducible path):
  gh run list --workflow pr.yaml --branch master -L 300 --json ... > runs.json ; scripts/ci-status.sh failures <sha> for jobs.tsv ;
  scripts/prepush-guard.sh --base <merge-base with the previous push> --head <sha> --plan for plan.tsv.
"""
import argparse
import importlib.util
import json
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("landing", os.path.join(HERE, "landing.py"))
landing = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(landing)

RED = {"failure", "timed_out", "startup_failure"}  # MUTATE-RED
GREEN = {"success"}


def read(d, name):
    with open(os.path.join(d, name), encoding="utf-8") as f:
        return f.read()


def tsv(text, n):
    out = {}
    for line in text.splitlines():
        if not line or line.startswith("#"):
            continue
        f = line.split("\t")
        f += [""] * (n - len(f))
        out[f[0][:8]] = f[1:]
    return out


def episodes(runs, t0, now):
    """[{first, fix, start, end, open}] for episodes starting inside [t0, now]; first/fix are run dicts."""
    done = sorted((r for r in runs if r["status"] == "completed"), key=lambda r: r["u"])
    eps, cur = [], None
    for r in done:
        if r["concl"] in RED and cur is None:
            cur = {"first": r, "start": r["u"]}
        elif r["concl"] in GREEN and cur is not None:
            cur.update(fix=r, end=r["u"], open=False)
            eps.append(cur)
            cur = None
    if cur is not None:
        cur.update(fix=None, end=now, open=True)
        eps.append(cur)
    return [e for e in eps if t0 <= e["start"] < now]


def analyse(d, since, now):
    runs = landing.load_runs(read(d, "runs.json"))
    git = landing.load_git(read(d, "git.tsv"))
    jobs = {k: v[0] for k, v in tsv(read(d, "jobs.tsv"), 2).items()}
    plan = tsv(read(d, "plan.tsv"), 3)
    plan138 = tsv(read(d, "plan-p138.tsv"), 3)
    classes = tsv(read(d, "classes.tsv"), 6)
    t0, tn = landing.ts(since), landing.ts(now)
    rows = []
    for i, e in enumerate(episodes(runs, t0, tn), 1):
        f8 = e["first"]["sha"][:8]
        cls = classes.get(f8, ["unclassified", "", "-", "-", ""])
        key = cls[2]
        sel = plan.get(f8, ["", ""])[1]
        sel138 = plan138.get(f8, ["", ""])[1]
        ran = key != "-" and key in sel
        ran138 = key != "-" and key in sel138
        on_red = [r for r in runs if e["start"] < r["c"] < e["end"] and not (e["fix"] and r["sha"] == e["fix"]["sha"])]
        rows.append({
            "n": i, "first": f8, "subject": git.get(e["first"]["sha"], {"s": "?"})["s"], "start": e["start"], "end": e["end"],
            "open": e["open"], "minutes": (e["end"] - e["start"]) / 60.0, "fix": e["fix"]["sha"][:8] if e["fix"] else "-",
            "fix_subject": git.get(e["fix"]["sha"], {"s": "?"})["s"] if e["fix"] else "-",
            "jobs": jobs.get(f8, "?"), "class": cls[0], "check": cls[1], "ran": ran, "ran138": ran138,
            "on_red": len(on_red), "red_on_red": sum(1 for r in on_red if r["concl"] in RED),
            "prevented_by": [p for p in cls[3].split(",") if p and p != "-"], "note": cls[4],
        })
    by = {}
    for r in rows:
        c = by.setdefault(r["class"], [0, 0.0])
        c[0] += 1
        c[1] += r["minutes"]
    top = sorted(by.items(), key=lambda kv: (-kv[1][0], -kv[1][1], kv[0]))
    red_s = sum(r["minutes"] for r in rows) * 60.0
    return {
        "rows": rows, "by_class": by, "top_class": top[0][0] if top else "-", "red_minutes": red_s / 60.0,
        "window_minutes": (tn - t0) / 60.0, "red_share": 100.0 * red_s / (tn - t0) if tn > t0 else 0.0,
        "p148": sum(r["red_on_red"] for r in rows), "pushes_on_red": sum(r["on_red"] for r in rows),
        "p138": sum(1 for r in rows if r["ran138"] and not r["ran"]),
        "land_lock": sum(1 for r in rows if "land-lock" in r["prevented_by"]),
        "stamp_carry": sum(1 for r in rows if "stamp-carry" in r["prevented_by"]),
    }


def hhmm(t):
    return landing.iso(t)[5:16].replace("T", " ")


def table(a):
    rows = a["rows"]
    o = ["| # | first red | commit | failing check | class | ran locally | pushes on red | time to green | fixed by |",
         "|---|---|---|---|---|---|---|---|---|"]
    for r in rows:
        dur = "%d min%s" % (round(r["minutes"]), " (open)" if r["open"] else "")
        o.append("| %d | `%s` %s | %s | %s | %s | %s | %d (%d red) | %s | %s |" % (
            r["n"], r["first"], hhmm(r["start"]), r["subject"].replace("|", "/")[:60], r["check"].replace("|", "/"), r["class"],
            "yes" if r["ran"] else "no", r["on_red"], r["red_on_red"], dur,
            "`%s` %s" % (r["fix"], r["fix_subject"].replace("|", "/")[:48]) if r["fix"] != "-" else "-"))
    o += ["", "| class | episodes | red minutes |", "|---|---|---|"]
    for c, (n, m) in sorted(a["by_class"].items(), key=lambda kv: (-kv[1][0], -kv[1][1], kv[0])):
        o.append("| %s | %d | %d |" % (c, n, round(m)))
    o += ["", "episodes %d; red %d of %d min (%.1f%% of the window); most common class %s; pushes landed on a red master (closing run excluded) %d,"
          " of which red %d" % (len(rows), round(a["red_minutes"]), round(a["window_minutes"]), a["red_share"], a["top_class"],
                                a["pushes_on_red"], a["p148"]),
          "", "| fix | reds prevented | how counted |", "|---|---|---|",
          "| p148 red-check | %d red runs (upper bound) | red runs created while master was already red; a declared fix may still pass |" % a["p148"],
          "| p138 check-fast selection | %d of %d episodes | episodes whose failing check the p138 guard selects and master's does not |" % (a["p138"], len(rows)),
          "| land-lock | %d of %d episodes | episodes classed semantic-merge (each side green alone) |" % (a["land_lock"], len(rows)),
          "| stamp carry | %d of %d episodes | carry removes re-runs, not reds; it adds the semantic-merge residual |" % (a["stamp_carry"], len(rows))]
    return "\n".join(o) + "\n"


def selftest():
    def run(c, u, concl, sha):
        return {"databaseId": 1, "headSha": sha, "event": "push", "status": "completed", "conclusion": concl,
                "createdAt": "2026-12-13T%sZ" % c, "startedAt": "2026-12-13T%sZ" % c, "updatedAt": "2026-12-13T%sZ" % u}
    rs = [run("11:00:00", "11:10:00", "success", "a0000000" + "0" * 32),
          run("13:00:00", "13:10:00", "failure", "a1000000" + "0" * 32),  # E1 first red
          run("13:12:00", "13:20:00", "failure", "a1100000" + "0" * 32),  # push on red, red
          run("13:21:00", "13:22:00", "cancelled", "a1200000" + "0" * 32),  # push on red, neutral
          run("13:25:00", "13:35:00", "success", "a1300000" + "0" * 32),  # closes E1 (25 min)
          run("14:00:00", "14:10:00", "success", "a2000000" + "0" * 32),
          run("15:00:00", "15:10:00", "failure", "a3000000" + "0" * 32),  # E2 first red
          run("15:20:00", "15:30:00", "success", "a3100000" + "0" * 32),  # closes E2 (20 min)
          run("16:00:00", "16:10:00", "success", "a4000000" + "0" * 32),
          run("16:30:00", "16:35:00", "cancelled", "a5000000" + "0" * 32),  # neutral: must not start an episode
          run("17:00:00", "17:10:00", "failure", "a6000000" + "0" * 32)]  # E3 first red, open at now 18:00 (50 min)
    with tempfile.TemporaryDirectory(prefix="reds-selftest.") as d:
        def w(n, s):
            with open(os.path.join(d, n), "w", encoding="utf-8") as f:
                f.write(s)
        w("runs.json", json.dumps(rs))
        w("git.tsv", "".join("%s\t\t2026-12-13T10:00:00Z\t2026-12-13T10:00:00Z\tsubject %s\n" % (r["headSha"], r["headSha"][:8]) for r in rs))
        w("jobs.tsv", "a1000000\tjob-x\na3000000\tjob-y\na6000000\tjob-z\n")
        w("plan.tsv", "a1000000\tb\tselect:suite=k1.sh\na3000000\tb\tselect:suite=other.sh\na6000000\tb\t\n")
        w("plan-p138.tsv", "a1000000\tb\tselect:suite=k1.sh\na3000000\tb\tselect:suite=k2.sh\na6000000\tb\t\n")
        w("classes.tsv", "a1000000\tsemantic-merge\tcheck one\tk1\tland-lock\t-\na3000000\tgate-not-selected\tcheck two\tk2\t-\t-\n"
                         "a6000000\tgate-not-selected\tcheck three\t-\t-\t-\n")
        a = analyse(d, "2026-12-13T12:00:00Z", "2026-12-13T18:00:00Z")
        t = table(a)
    r = a["rows"]
    cases = [
        ("three episodes (the cancelled run starts none)", 3, len(r)),
        ("first red shas", ["a1000000", "a3000000", "a6000000"], [x["first"] for x in r]),
        ("durations in minutes", [25, 20, 50], [round(x["minutes"]) for x in r]),
        ("E3 is open", [False, False, True], [x["open"] for x in r]),
        ("fixing shas", ["a1300000", "a3100000", "-"], [x["fix"] for x in r]),
        ("red share of 360 min = 95", 95, round(a["red_minutes"])),
        ("red share percent", "26.4", "%.1f" % a["red_share"]),
        ("pushes on red excl. closing run: E1 has 2 (one red, one cancelled)", [2, 0, 0], [x["on_red"] for x in r]),
        ("red runs on red (p148 upper bound)", 1, a["p148"]),
        ("ran locally per the master plan", [True, False, False], [x["ran"] for x in r]),
        ("p138 would add exactly the E2 selection", 1, a["p138"]),
        ("land-lock prevents the semantic merge", 1, a["land_lock"]),
        ("stamp carry prevents none", 0, a["stamp_carry"]),
        ("most common class", "gate-not-selected", a["top_class"]),
        ("failing jobs are read per first-red sha", ["job-x", "job-y", "job-z"], [x["jobs"] for x in r]),
        ("table is deterministic", t, table(a)),
    ]
    bad = 0
    for name, want, got in cases:
        ok = want == got
        bad += not ok
        print("  %s %-72s %s" % ("ok  " if ok else "FAIL", name, got if ok else "want=%r got=%r" % (want, got)))
    print("%d cases, %d failed" % (len(cases), bad))
    return 1 if bad else 0


SNAP_ARGS = ["--since", "2026-12-13T00:00:00Z", "--now", "2026-12-14T08:30:00Z"]


def proof(snap):
    import shutil
    import subprocess
    bad = 0

    def case(name, ok):
        nonlocal bad
        bad += not ok
        print("  %s %s" % ("ok  " if ok else "FAIL", name))

    def py(script, *args):
        return subprocess.run([sys.executable, "-I", "-B", script, *args], capture_output=True, text=True)
    me = os.path.abspath(__file__)
    case("synthetic selftest passes", py(me, "selftest").returncode == 0)
    want = read(snap, "table.md")
    case("snapshot table reproduces the committed table.md byte for byte", py(me, "table", "--dir", snap, *SNAP_ARGS).stdout == want)
    with tempfile.TemporaryDirectory(prefix="reds-proof.") as t:
        src = read(os.path.dirname(me), "reds.py")
        mut = src.replace('"startup_failure"}  # MUTATE-RED', '"startup_failure", "cancelled"}  # MUTATE-RED')
        case("mutation applies (cancelled counted as red)", mut != src)
        shutil.copy(os.path.join(HERE, "landing.py"), os.path.join(t, "landing.py"))
        with open(os.path.join(t, "reds.py"), "w", encoding="utf-8") as f:
            f.write(mut)
        case("mutation: synthetic selftest goes RED", py(os.path.join(t, "reds.py"), "selftest").returncode == 1)
        case("mutation: snapshot table changes", py(os.path.join(t, "reds.py"), "table", "--dir", snap, *SNAP_ARGS).stdout != want)
    print("%d failed" % bad)
    return 1 if bad else 0


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    t = sub.add_parser("table")
    t.add_argument("--dir", required=True)
    t.add_argument("--now", required=True)
    t.add_argument("--since", required=True)
    sub.add_parser("selftest")
    pr = sub.add_parser("proof")
    pr.add_argument("--dir", default=os.path.join(HERE, "data", "2026-12-14-reds"))
    a = ap.parse_args()
    if a.cmd == "selftest":
        return selftest()
    if a.cmd == "proof":
        return proof(a.dir)
    sys.stdout.write(table(analyse(a.dir, a.since, a.now)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
