Implement the following ticket in this repository. The repository is read-only for you: copy it to your temporary directory, work there, run its tests on the copy (`python3 -m unittest discover -s tests -t .`), and return your change as ONE unified diff in a diff code block (git diff format, paths relative to the repository root). Add tests for the new behaviour.

Ticket ADM-902. An admin uploads a CSV of 5,000 users and `import_users` dies at row 3,112 with a bare `ValueError`: the first 3,111 rows are stored, the caller cannot tell which, and the other rows are never tried. Add `import_users_report(rows, repo)` to `signup/importer.py`; `import_users` stays exactly as it is. It tries EVERY row, in order, and returns a list with one result per input row, in input order. A result is a plain dict with exactly these keys: `{"index": i, "status": "ok", "id": <whatever repo.add returned>}` or `{"index": i, "status": "error", "code": <code>}` (`index` is the row's 0-based position). Codes:
- `invalid_row`: the row is not a dict.
- `invalid_email`: `email` is missing or not a `str`, or after `strip()` + `lower()` it is empty, contains whitespace, or does not contain exactly one `@` with a non-empty part on each side.
- `duplicate`: the normalised email equals that of an EARLIER row of this same call that was stored successfully (status `ok`); `repo.add` is not called for it. A repeat of an earlier row that failed (any error) is NOT a duplicate and is tried on its own merits.
- `already_exists`: `repo.add` raised `EmailTaken`.
- `store_failed`: `repo.add` raised any other `Exception` (including `RepoUnavailable`). The failure of one row never stops the rest.
Only `Exception` is caught: a `BaseException` such as `KeyboardInterrupt` raised by the repository propagates out at once. A row that fails validation never reaches `repo.add`; a row's `name` is passed through as today (`row.get("name", "")`). The text of an exception must never appear in a result (a result carries only the keys above).

Existing tests must keep passing.
