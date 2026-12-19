#!/usr/bin/env python3
"""ledger.py -- ONE cumulative spend ledger per preregistration (p385), so a new --out file cannot reset what a prereg has spent.

  ledger.py path    <prereg.yaml>                       -> the ledger path: <prereg>.spend.jsonl (sentinel: <prereg>.spend.started)
  ledger.py prior   <ledger>                            -> USD already spent under this prereg (4 decimals); exit 2 if the ledger is tampered/unreadable
  ledger.py begin   <ledger> <out> <start-spent> <p90-est> <run-cap>   -> records a run start, prints its TOKEN
  ledger.py end     <ledger> <token> <start-spent> <final-spent>       -> records the run's delta (final - start, never negative)
  ledger.py verify  <ledger> <token>                    -> exit 0 only for a begun, not-yet-ended run (run.sh's check)
  ledger.py single  <ledger> <task> <max-budget-usd>    -> records an EVAL_UNBUDGETED_SINGLE_CELL cell, counted at its max_budget_usd

prior = sum of ended runs' deltas + (a run that began but never ended, e.g. a crash: its p90 estimate) + each single cell's cap.
A missing ledger means 0 ONLY for the first run of a prereg: the first record also writes the sentinel file, and a missing ledger with a
sentinel present is a deleted ledger -> exit 2 (fail closed). Both files deleted together is not detectable here (they sit beside the
prereg, so the deletion shows in git). Concurrent runs of one prereg are not serialised: do not start two at once.
"""
import json
import math
import os
import sys
import time

sys.dont_write_bytecode = True


class Bad(Exception):
    pass


def paths(ledger):
    return ledger, ledger[:-len(".jsonl")] + ".started" if ledger.endswith(".jsonl") else ledger + ".started"


def records(ledger):
    lg, sent = paths(ledger)
    if not os.path.exists(lg):
        if os.path.exists(sent):
            raise Bad("the spend ledger %s is missing but its run-start marker %s exists: a deleted ledger (fail closed)" % (lg, sent))
        return []
    recs = []
    for n, line in enumerate(open(lg, encoding="utf-8"), 1):
        if not line.strip():
            continue
        try:
            r = json.loads(line)
        except ValueError:
            raise Bad("%s line %d is not JSON" % (lg, n))
        if not isinstance(r, dict) or r.get("t") not in ("run", "end", "single"):
            raise Bad("%s line %d is not a ledger record" % (lg, n))
        recs.append(r)
    if not recs:
        raise Bad("the spend ledger %s is empty" % lg)
    return recs


def num(x, what):
    if isinstance(x, bool) or not isinstance(x, (int, float)) or not math.isfinite(x) or x < 0:
        raise Bad("%s is not a finite number >= 0: %r" % (what, x))
    return float(x)


def prior(ledger):
    recs = records(ledger)
    ended = {r.get("id") for r in recs if r["t"] == "end"}
    total = 0.0
    for r in recs:
        if r["t"] == "end":
            total += num(r.get("delta"), "end.delta")
        elif r["t"] == "run" and r.get("id") not in ended:
            total += num(r.get("est"), "run.est")
        elif r["t"] == "single":
            total += num(r.get("cap"), "single.cap")
    return total


def append(ledger, rec):
    records(ledger)   # refuses a tampered / deleted ledger before anything is added
    lg, sent = paths(ledger)
    if not os.path.exists(sent):
        with open(sent, "w", encoding="utf-8") as f:
            f.write("%s\n" % time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()))
    rec["ts"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    with open(lg, "a", encoding="utf-8") as f:
        f.write(json.dumps(rec, sort_keys=True) + "\n")


def main(a):
    if len(a) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    cmd, lg = a[1], a[2]
    try:
        if cmd == "path":
            print(lg + ".spend.jsonl"); return 0
        if cmd == "prior":
            print("%.4f" % prior(lg)); return 0
        if cmd == "begin" and len(a) == 7:
            tok = "%d-%d" % (int(time.time() * 1000), os.getpid())
            append(lg, {"t": "run", "id": tok, "out": a[3], "start": num(float(a[4]), "start-spent"), "est": num(float(a[5]), "p90-est"), "cap": num(float(a[6]), "run-cap")})
            print(tok); return 0
        if cmd == "end" and len(a) == 6:
            append(lg, {"t": "end", "id": a[3], "delta": max(0.0, num(float(a[5]), "final-spent") - num(float(a[4]), "start-spent"))}); return 0
        if cmd == "verify" and len(a) == 4:
            recs = records(lg)
            began = any(r["t"] == "run" and r.get("id") == a[3] for r in recs)
            ended = any(r["t"] == "end" and r.get("id") == a[3] for r in recs)
            return 0 if began and not ended else 2
        if cmd == "single" and len(a) == 5:
            append(lg, {"t": "single", "task": a[3], "cap": num(float(a[4]), "max-budget-usd")}); return 0
    except (Bad, ValueError, OSError) as ex:
        print("ledger: REFUSED -- %s" % ex, file=sys.stderr); return 2
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
