#!/usr/bin/env python3
"""papers-registry-check.py -- the papers loop: benchmarks/papers.tsv must keep every paper decision honest.

Rules (each prints `FAIL <rule> <id> <detail>`; exit 1 on any FAIL, 2 on a bad root/registry):
  MISSING-ARTEFACT  an adopted row's artefact path does not exist under the root
  UNREGISTERED-GATE an adopted row's gate is not a selftest listed in benchmarks/selftest-weights.tsv (or the file is missing)
  STALE-PENDING     a pending row's date is more than 30 days before today: adopt it or reject it with a reason
  NO-REASON         a rejected row has an empty reason
  BAD-ROW           wrong column count, empty id/citation/claim, duplicate id, unknown status, or a date that is not YYYY-MM-DD
Usage: papers-registry-check.py [--root DIR] [--today YYYY-MM-DD]
"""
import argparse, datetime, os, sys

COLS = ["id", "citation", "claim", "artefact", "gate", "status", "date", "reason"]
STATUS = {"adopted", "rejected", "pending"}
MAX_PENDING_DAYS = 30


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
    ap.add_argument("--today", default=datetime.date.today().isoformat())
    a = ap.parse_args()
    reg = os.path.join(a.root, "benchmarks", "papers.tsv")
    wts = os.path.join(a.root, "benchmarks", "selftest-weights.tsv")
    if not os.path.isfile(reg) or not os.path.isfile(wts):
        print("papers-registry-check: registry or selftest-weights missing under", a.root, file=sys.stderr)
        return 2
    today = datetime.date.fromisoformat(a.today)
    gates = set()
    for ln in open(wts):
        if ln.strip() and not ln.startswith("#"):
            gates.add(ln.split("\t")[0].strip())
    fails, seen, n = [], set(), 0
    for ln in open(reg):
        ln = ln.rstrip("\n")
        if not ln.strip() or ln.startswith("#"):
            continue
        n += 1
        f = ln.split("\t")
        if len(f) != len(COLS):
            fails.append(("BAD-ROW", f[0], "%d columns, want %d" % (len(f), len(COLS))))
            continue
        r = dict(zip(COLS, (x.strip() for x in f)))
        i = r["id"] or "?"
        if not (r["id"] and r["citation"] and r["claim"]):
            fails.append(("BAD-ROW", i, "empty id, citation or claim"))
        if r["id"] in seen:
            fails.append(("BAD-ROW", i, "duplicate id"))
        seen.add(r["id"])
        if r["status"] not in STATUS:
            fails.append(("BAD-ROW", i, "status %r" % r["status"]))
            continue
        try:
            d = datetime.date.fromisoformat(r["date"])
        except ValueError:
            fails.append(("BAD-ROW", i, "date %r" % r["date"]))
            continue
        if r["status"] == "adopted":
            if r["artefact"] in ("", "-") or not os.path.exists(os.path.join(a.root, r["artefact"])):
                fails.append(("MISSING-ARTEFACT", i, r["artefact"]))
            if r["gate"] not in gates or not os.path.isfile(os.path.join(a.root, r["gate"])):
                fails.append(("UNREGISTERED-GATE", i, r["gate"]))
        elif r["status"] == "pending":
            if (today - d).days > MAX_PENDING_DAYS:
                fails.append(("STALE-PENDING", i, "%d days since %s" % ((today - d).days, r["date"])))
        elif r["status"] == "rejected" and r["reason"] in ("", "-"):
            fails.append(("NO-REASON", i, "rejected without a reason"))
    for rule, i, d in fails:
        print("FAIL %s %s %s" % (rule, i, d))
    print("papers-registry-check: %d rows, %d FAIL" % (n, len(fails)))
    return 1 if fails else 0


sys.exit(main())
