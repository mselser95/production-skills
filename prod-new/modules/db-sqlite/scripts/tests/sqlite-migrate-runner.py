#!/usr/bin/env python3
"""sqlite-migrate-runner.py READY MIGRATE_PY ARGS...: run bootstrap/migrate.py UNMODIFIED under a statement trace, for the race tests.
The shipped migrator carries no test hook; the signals come from here, from what sqlite3 reports about the connection it opens:
  READY         created when the migrator starts `BEGIN ...` (its ledger peek is done, the next thing is the write-lock wait)
  READY.locked  created when the first statement AFTER a BEGIN starts: that statement only runs once BEGIN returned, i.e. the
                write lock is HELD. A deferred BEGIN (no lock taken) lets the next statement start at once, so the marker shows up
                while another connection still holds the lock, which is exactly what the test must catch.
TEST-ONLY park point, lives here and never in migrate.py: with RUNNER_PARK_UNTIL=<file> in the environment the runner, at the FIRST BEGIN
(the unlocked ledger peek is done, BEGIN IMMEDIATE has not started), blocks until <file> exists (bounded, 60 s). The test then builds the
interleaving "A peeked an empty ledger, B migrated to completion, A takes the lock" instead of hoping the scheduler produces it."""
import os, re, runpy, sqlite3, sys, time

sys.dont_write_bytecode = True
ready, script = sys.argv[1], sys.argv[2]
sys.argv = [script] + sys.argv[3:]
begun = [False]
park = [os.environ.get("RUNNER_PARK_UNTIL")]


LEAD = re.compile(r"\A(?:\s+|/\*.*?\*/|--[^\n]*(?:\n|\Z))+", re.S)   # whitespace and SQL comments before the first keyword


def trace(stmt):
    if LEAD.sub("", stmt, count=1).upper().startswith("BEGIN"):
        open(ready, "a").close()
        if park[0]:
            gate, park[0], t_end = park[0], None, time.time() + 60
            while not os.path.exists(gate) and time.time() < t_end: time.sleep(0.001)
        begun[0] = True
    elif begun[0]:
        open(ready + ".locked", "a").close()
        begun[0] = False


_connect = sqlite3.connect


def connect(*a, **k):
    c = _connect(*a, **k)
    c.set_trace_callback(trace)
    return c


sqlite3.connect = connect
runpy.run_path(script, run_name="__main__")
