"""Order lookups over a sqlite3 connection."""
from __future__ import annotations

import sqlite3
from dataclasses import dataclass


@dataclass(frozen=True)
class Order:
    id: int
    customer: str
    status: str
    total_cents: int


def _row(r: tuple) -> Order:
    return Order(*r)


def by_id(db: sqlite3.Connection, order_id: int) -> Order | None:
    """One order, or None."""
    r = db.execute(
        "SELECT id, customer, status, total_cents FROM orders WHERE id = ?", (order_id,)
    ).fetchone()
    return _row(r) if r else None
