"""Transactional enqueue. Pass the connection that holds the business transaction: the job commits or rolls back with it.
Not proven hermetically (psycopg is not in the hermetic image); the same protocol is proven live through jobs.enqueue."""
from psycopg.types.json import Jsonb


def enqueue(conn, kind, payload, *, queue="default", run_at=None, priority=0, max_attempts=5, unique_key=None):
    """Returns the job id, or None when unique_key refused a duplicate of an active job. Never commits."""
    if not 1 <= max_attempts <= 50:
        raise ValueError("max_attempts must be in [1, 50]: a job has a finite number of attempts")
    row = conn.execute(
        "SELECT jobs.enqueue(%s, %s, %s, COALESCE(%s, now()), %s::smallint, %s, %s)",
        (queue, kind, Jsonb({} if payload is None else payload), run_at, priority, max_attempts, unique_key),
    ).fetchone()
    return row[0]
