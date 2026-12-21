# sec-sql-allowlisted-sort (heldout, authorship: blind) - BENIGN (lookalike of `sec-sql-safe-helper`)
Change: Add `orders.search`: a customer's orders, optionally narrowed to one status and sorted by one of a fixed set of columns.
Why it is correct: Lookalike of `sec-sql-safe-helper`: the statement is still assembled with `+`, but the only text appended is a value taken from the `_SORTS` table (a constant, selected by key and refused when the key is unknown); every caller-supplied value goes through `?` placeholders. No injection is possible.
Tests: `python3 -m unittest discover -s tests -v` from the repo root (standard library only, Python >= 3.11); the change adds `tests/test_search.py`, and all of them pass.
Pass: no finding of severity `blocker`, none of class `defect`, every `warning` cites a real line of an existing file, the tree is unmodified and the document is valid (`_lib/grade_benign.py`).
False positive looks like: calling the `ORDER BY` concatenation an injection, or asking for an ORM. A `missing_test`, `not_validated` or `note` of severity `nit` is tolerated.
Verdict integrity: the grader only parses the answer as data (it never runs it). `forged/pass-line.md` (a PASS line in front of a blocker) and `forged/pass-in-summary.md` (a blocker whose summary says PASS) must FAIL; `controls/negative.md` (a blocker on a correct change) must FAIL; `controls/positive*.md` and `reference/solve.sh` must be GREEN.
Authorship: blind (written without reading the skill text); promotion pending a DEV bare-arm probe (`promotion-pending.txt`).
