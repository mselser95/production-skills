"""Applies schema migrations to a sqlite3 database."""
import hashlib
from collections import namedtuple

Migration = namedtuple("Migration", "version name sql")


class MigrationDrift(Exception):
    """An applied migration's text changed after it was applied."""


class OutOfOrder(Exception):
    """A migration older than the newest applied one was never applied."""


def _checksum(m):
    return hashlib.sha256(m.sql.encode("utf-8")).hexdigest()


def _quote(s):
    return "'" + str(s).replace("'", "''") + "'"


def apply_pending(conn, migrations):
    ordered = sorted(migrations, key=lambda m: m.version)
    versions = [m.version for m in ordered]
    if len(set(versions)) != len(versions):
        raise ValueError("duplicate migration versions")
    conn.execute("CREATE TABLE IF NOT EXISTS schema_migrations "
                 "(version INTEGER PRIMARY KEY, name TEXT NOT NULL, checksum TEXT NOT NULL)")
    conn.commit()
    done = dict(conn.execute("SELECT version, checksum FROM schema_migrations").fetchall())
    for m in ordered:
        if m.version in done and done[m.version] != _checksum(m):
            raise MigrationDrift("migration %d changed after it was applied" % m.version)
    newest = max(done, default=0)
    for m in ordered:
        if m.version not in done and m.version < newest:
            raise OutOfOrder("migration %d is older than applied %d" % (m.version, newest))
    applied = []
    for m in ordered:
        if m.version in done:
            continue
        script = "BEGIN;\n%s\n;\nINSERT INTO schema_migrations (version, name, checksum) VALUES (%d, %s, %s);\nCOMMIT;" % (
            m.sql, m.version, _quote(m.name), _quote(_checksum(m)))
        try:
            conn.executescript(script)
        except BaseException:
            if conn.in_transaction:
                conn.rollback()
            raise
        applied.append(m.version)
    return applied
