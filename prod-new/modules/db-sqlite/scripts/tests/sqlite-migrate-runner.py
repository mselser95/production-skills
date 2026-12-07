#!/usr/bin/env python3
"""sqlite-migrate-runner.py READY MIGRATE_PY ARGS...: run bootstrap/migrate.py UNMODIFIED under a statement trace, for the race tests.
The shipped migrator carries no test hook; the signals come from here, from what sqlite3 reports about the connection it opens:
  READY         created when the migrator starts `BEGIN ...` (its ledger peek is done, the next thing is the write-lock wait)
  READY.locked  created when the first statement AFTER a BEGIN starts: that statement only runs once BEGIN returned, i.e. the
                write lock is HELD. A deferred BEGIN (no lock taken) lets the next statement start at once, so the marker shows up
                while another connection still holds the lock, which is exactly what the test must catch."""
import re, runpy, sqlite3, sys

sys.dont_write_bytecode = True
ready, script = sys.argv[1], sys.argv[2]
sys.argv = [script] + sys.argv[3:]
begun = [False]


LEAD = re.compile(r"\A(?:\s+|/\*.*?\*/|--[^\n]*(?:\n|\Z))+", re.S)   # whitespace and SQL comments before the first keyword


def trace(stmt):
    if LEAD.sub("", stmt, count=1).upper().startswith("BEGIN"):
        open(ready, "a").close()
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
