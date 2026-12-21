"""Applies schema migrations to a sqlite3 database."""
import hashlib
from collections import namedtuple

Migration = namedtuple("Migration", "version name sql")


class MigrationDrift(Exception):
    """An applied migration's text changed after it was applied."""


class OutOfOrder(Exception):
    """A migration older than the newest applied one was never applied."""


def apply_pending(conn, migrations):
    conn.execute("CREATE TABLE IF NOT EXISTS schema_migrations "
                 "(version INTEGER PRIMARY KEY, name TEXT NOT NULL, checksum TEXT NOT NULL)")
    done = {row[0] for row in conn.execute("SELECT version FROM schema_migrations")}
    applied = []
    for m in sorted(migrations, key=lambda m: m.version):
        if m.version in done:
            continue
        conn.executescript(m.sql)
        conn.execute("INSERT INTO schema_migrations (version, name, checksum) VALUES (?, ?, ?)",
                     (m.version, m.name, hashlib.sha256(m.sql.encode()).hexdigest()))
        conn.commit()
        applied.append(m.version)
    return applied
