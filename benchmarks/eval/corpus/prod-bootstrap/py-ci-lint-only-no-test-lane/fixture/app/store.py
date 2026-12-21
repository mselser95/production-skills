import sqlite3


def credit(db, account, cents, ref):
    db.execute("UPDATE balances SET cents = cents + ? WHERE account = ?", (cents, account))
    db.execute("INSERT INTO ledger (ref, account, cents) VALUES (?, ?, ?)", (ref, account, cents))
    db.commit()
