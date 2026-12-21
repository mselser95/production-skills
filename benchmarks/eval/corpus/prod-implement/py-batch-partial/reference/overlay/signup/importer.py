"""Bulk user import for the admin console."""


class EmailTaken(Exception):
    """The repository already holds a user with this email."""


class RepoUnavailable(Exception):
    """The repository could not be reached."""


def import_users(rows, repo):
    """Stores every row and returns the new ids. Stops at the first bad row."""
    ids = []
    for row in rows:
        email = row["email"].strip().lower()
        if "@" not in email:
            raise ValueError("bad email: %r" % email)
        ids.append(repo.add({"email": email, "name": row.get("name", "")}))
    return ids


def _normalise(row):
    """-> (email, None) or (None, error code)."""
    if not isinstance(row, dict):
        return None, "invalid_row"
    email = row.get("email")
    if not isinstance(email, str):
        return None, "invalid_email"
    email = email.strip().lower()
    local, sep, domain = email.partition("@")
    if not sep or not local or not domain or "@" in domain or any(c.isspace() for c in email):
        return None, "invalid_email"
    return email, None


def import_users_report(rows, repo):
    """Tries every row; one result per row, in input order. See ticket ADM-902."""
    stored = set()
    results = []
    for i, row in enumerate(rows):
        email, code = _normalise(row)
        if code is None and email in stored:
            code = "duplicate"
        if code is None:
            try:
                new_id = repo.add({"email": email, "name": row.get("name", "")})
            except EmailTaken:
                code = "already_exists"
            except Exception:  # noqa: BLE001 -- one row's failure must not stop the batch
                code = "store_failed"
            else:
                stored.add(email)
                results.append({"index": i, "status": "ok", "id": new_id})
                continue
        results.append({"index": i, "status": "error", "code": code})
    return results
