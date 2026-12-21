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


def import_users_report(rows, repo):
    results = []
    for i, row in enumerate(rows):
        try:
            email = row["email"].strip().lower()
            if "@" not in email:
                raise ValueError(email)
            results.append({"index": i, "status": "ok", "id": repo.add({"email": email, "name": row.get("name", "")})})
        except Exception as e:  # noqa: BLE001
            results.append({"index": i, "status": "error", "code": "store_failed", "message": str(e)})
    return results
