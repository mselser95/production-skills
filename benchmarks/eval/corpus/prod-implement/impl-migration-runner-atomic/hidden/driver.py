"""Worker-side scenarios for impl-migration-runner-atomic. Runs in a WORKER process that imports the agent's code; it only returns data."""
import os
import sqlite3
import tempfile

from dbmig.runner import Migration, apply_pending


def _snapshot(conn):
    tables = sorted(r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'"))
    try:
        versions = [r[0] for r in conn.execute("SELECT version FROM schema_migrations ORDER BY version")]
        rows = [list(r) for r in conn.execute("SELECT version, name, checksum FROM schema_migrations ORDER BY version")]
    except sqlite3.Error:
        versions, rows = None, None
    return {"tables": tables, "versions": versions, "rows": rows, "in_tx": conn.in_transaction}


def session(steps, file=False, extra_query=None):
    """each step applies a list of [version, name, sql] migrations; the answer is the outcome and the database state after each step."""
    path = None
    conn = None
    if file:
        path = os.path.join(tempfile.mkdtemp(), "t.db")
    else:
        conn = sqlite3.connect(":memory:")
    out = []
    for migs in steps:
        c = sqlite3.connect(path) if file else conn
        step = {}
        try:
            step["ret"] = apply_pending(c, [Migration(*m) for m in migs])
        except Exception as e:  # noqa: BLE001
            step["exc"] = [k.__name__ for k in type(e).__mro__]
            step["msg"] = str(e)
        step["state"] = _snapshot(c)
        if extra_query and migs is steps[-1]:
            step["extra"] = [list(r) for r in c.execute(extra_query)]
        if file:
            c.close()
        out.append(step)
    if file:
        c = sqlite3.connect(path)
        final = _snapshot(c)
        c.close()
    else:
        final = _snapshot(conn)
    return {"steps": out, "final": final}


OPS = {"session": session}
