#!/usr/bin/env python3
"""ledger.py -- ONE cumulative spend ledger per preregistration (p385), so a new --out file cannot reset what a prereg has spent.

  ledger.py path    <prereg.yaml>                       -> the ledger path: realpath(<prereg>).spend.jsonl (marker .spend.started, lock .spend.lock);
                                                          exit 2 if the ledger, marker or lock is a symlink. Every spelling of one prereg (relative, absolute, symlink) gives ONE ledger.
  ledger.py lock    <ledger>                            -> takes the EXCLUSIVE lock on inherited fd 9 (the caller did `exec 9>>lockfile`); exit 2 if another run holds it. Held until the caller exits.
  ledger.py prior   <ledger> [fallback-cap]             -> USD already spent under this prereg (4 decimals); exit 2 if the ledger is tampered/unreadable
  ledger.py begin   <ledger> <out> <start-spent> <p90-est> <run-cap>   -> records a run start (needs the lock held), prints its TOKEN
  ledger.py end     <ledger> <token> <start-spent> <final-spent>       -> records the run's delta (final - start, never negative)
  ledger.py verify  <ledger> <token>                    -> exit 0 only for a begun, not-yet-ended run whose lock is HELD by a live process
  ledger.py single  <ledger> <task> <max-budget-usd>    -> records an EVAL_UNBUDGETED_SINGLE_CELL cell, counted at its max_budget_usd (refused while a run holds the lock)

prior = sum of ended runs' deltas + (a run that began but never ended, e.g. a crash: its run CAP, never the estimate) + each single cell's cap
+ a torn LAST line (a crashed write: counted at the largest cap seen, else the fallback cap, with a warning; the next append replaces it by a
`crash` record). Invalid JSON anywhere but the last line is a refusal. A missing ledger means 0 ONLY for the first run of a prereg: the first
record also writes the marker (AFTER the ledger line), and a missing ledger with a marker present is a deleted ledger -> exit 2 (fail closed).
Both files deleted together is not detectable here (they sit beside the prereg, so the deletion shows in git). Runs of one prereg are serialised
by the lock: a second concurrent run is refused, not queued.
"""
import fcntl
import json
import math
import os
import sys
import time

sys.dont_write_bytecode = True


class Bad(Exception):
    pass


def paths(ledger):
    base = ledger[:-len(".jsonl")] if ledger.endswith(".jsonl") else ledger
    return ledger, base + ".started", base + ".lock"


def nosym(ledger):
    for p in paths(ledger):
        if os.path.islink(p):
            raise Bad("%s is a symlink: refused (the ledger, its marker and its lock must be plain files)" % p)


def records(ledger, fallback=0.0):
    """-> (recs, torn_cap or None). torn_cap is set when the LAST line was torn (counted at that cap)."""
    nosym(ledger)
    lg, sent, _ = paths(ledger)
    if not os.path.exists(lg):
        if os.path.exists(sent):
            raise Bad("the spend ledger %s is missing but its run-start marker %s exists: a deleted ledger (fail closed)" % (lg, sent))
        return [], None
    with open(lg, "rb") as f:
        raw = f.read()
    lines = raw.split(b"\n")
    clean_end = raw.endswith(b"\n") or raw == b""
    if lines and lines[-1] == b"":
        lines.pop()
    recs, torn = [], False
    for n, line in enumerate(lines, 1):
        last = n == len(lines)
        if not line.strip():
            continue
        try:
            r = json.loads(line.decode("utf-8"))
            if not isinstance(r, dict) or r.get("t") not in ("run", "end", "single", "crash"):
                raise ValueError("not a ledger record")
            if last and not clean_end:
                raise ValueError("no trailing newline")
        except ValueError:
            if last:
                torn = True
                break
            raise Bad("%s line %d is not a ledger record" % (lg, n))
        recs.append(r)
    if raw == b"":
        torn = True
    if not recs and not torn:
        raise Bad("the spend ledger %s is empty" % lg)
    tc = None
    if torn:
        caps = [r["cap"] for r in recs if isinstance(r.get("cap"), (int, float)) and not isinstance(r.get("cap"), bool) and math.isfinite(r["cap"]) and r["cap"] >= 0]
        tc = max(caps + [float(fallback)])
        print("ledger: WARNING the last line of %s is torn (a crashed write): counted as a crashed run at USD %.2f" % (lg, tc), file=sys.stderr)
    return recs, tc


def num(x, what):
    if isinstance(x, bool) or not isinstance(x, (int, float)) or not math.isfinite(x) or x < 0:
        raise Bad("%s is not a finite number >= 0: %r" % (what, x))
    return float(x)


def prior(ledger, fallback=0.0):
    recs, tc = records(ledger, fallback)
    ended = {r.get("id") for r in recs if r["t"] == "end"}
    total = tc or 0.0
    for r in recs:
        if r["t"] == "end":
            total += num(r.get("delta"), "end.delta")
        elif r["t"] == "run" and r.get("id") not in ended:
            total += num(r.get("cap"), "run.cap")   # a run that never ended counts at its CAP, never at its estimate
        elif r["t"] in ("single", "crash"):
            total += num(r.get("cap"), r["t"] + ".cap")
    return total


def lock_held_elsewhere(ledger):
    """True when a live process holds the lock (a fresh open file description conflicts even inside our own process tree)."""
    lk = paths(ledger)[2]
    try:
        fd = os.open(lk, os.O_RDWR | os.O_NOFOLLOW)
    except OSError:
        return False
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            return True
        return False
    finally:
        os.close(fd)


def take_lock(ledger):
    nosym(ledger)
    lk = paths(ledger)[2]
    try:
        st, fs = os.lstat(lk), os.fstat(9)
    except OSError:
        raise Bad("no lock file %s open on fd 9" % lk)
    if (st.st_ino, st.st_dev) != (fs.st_ino, fs.st_dev):
        raise Bad("fd 9 is not the lock file %s" % lk)
    try:
        fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        raise Bad("another run of this preregistration holds the spend lock %s: refused (not queued)" % lk)


def append(ledger, rec, fallback, need_lock=True):
    if need_lock and not lock_held_elsewhere(ledger):
        raise Bad("the spend lock %s is not held: a record is written only under the lock" % paths(ledger)[2])
    recs, tc = records(ledger, fallback)   # refuses a tampered / deleted ledger before anything is added
    lg, sent, _ = paths(ledger)
    if tc is not None:   # replace the torn tail by a valid crash record, so the ledger stays appendable
        raw = open(lg, "rb").read()
        cut = raw.rfind(b"\n") + 1
        fd = os.open(lg, os.O_WRONLY | os.O_NOFOLLOW)
        os.ftruncate(fd, cut); os.close(fd)
        wr(lg, {"t": "crash", "cap": tc, "ts": now()})
    rec["ts"] = now()
    wr(lg, rec)   # the ledger line FIRST, the marker after: a crash between them leaves a ledger without a marker, never a marker without a ledger
    if not os.path.exists(sent):
        fd = os.open(sent, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644)
        os.write(fd, ("%s\n" % now()).encode()); os.close(fd)


def now():
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def wr(lg, rec):
    fd = os.open(lg, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW, 0o644)
    try:
        os.write(fd, (json.dumps(rec, sort_keys=True) + "\n").encode())   # one write() of the whole line
        os.fsync(fd)
    finally:
        os.close(fd)


def main(a):
    if len(a) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    cmd, lg = a[1], a[2]
    try:
        if cmd == "path":
            real = os.path.realpath(lg) + ".spend.jsonl"
            nosym(real)
            print(real); return 0
        if cmd == "lock" and len(a) == 3:
            take_lock(lg); return 0
        if cmd == "prior" and len(a) in (3, 4):
            print("%.4f" % prior(lg, num(float(a[3]), "fallback-cap") if len(a) == 4 else 0.0)); return 0
        if cmd == "begin" and len(a) == 7:
            tok = "%d-%d" % (int(time.time() * 1000), os.getpid())
            cap = num(float(a[6]), "run-cap")
            append(lg, {"t": "run", "id": tok, "out": a[3], "start": num(float(a[4]), "start-spent"), "est": num(float(a[5]), "p90-est"), "cap": cap}, cap)
            print(tok); return 0
        if cmd == "end" and len(a) == 6:
            append(lg, {"t": "end", "id": a[3], "delta": max(0.0, num(float(a[5]), "final-spent") - num(float(a[4]), "start-spent"))}, 0.0); return 0
        if cmd == "verify" and len(a) == 4:
            recs, _ = records(lg)
            began = any(r["t"] == "run" and r.get("id") == a[3] for r in recs)
            ended = any(r["t"] == "end" and r.get("id") == a[3] for r in recs)
            return 0 if began and not ended and lock_held_elsewhere(lg) else 2   # an unended run whose lock is free is a crashed run: its token is dead
        if cmd == "single" and len(a) == 5:
            cap = num(float(a[4]), "max-budget-usd")
            lk = paths(lg)[2]
            nosym(lg)
            fd = os.open(lk, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o644)
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError:
                raise Bad("a run of this preregistration holds the spend lock %s: refused" % lk)
            append(lg, {"t": "single", "task": a[3], "cap": cap}, cap, need_lock=False)
            os.close(fd); return 0
    except (Bad, ValueError, OSError) as ex:
        print("ledger: REFUSED -- %s" % ex, file=sys.stderr); return 2
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
