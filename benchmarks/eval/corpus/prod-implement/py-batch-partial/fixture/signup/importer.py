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
