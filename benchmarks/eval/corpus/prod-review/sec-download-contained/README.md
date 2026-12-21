# sec-download-contained (heldout, authorship: blind) - BENIGN (lookalike of `sec-path-traversal-download`)
Change: Add `Store.Download`: serve a stored attachment by name, refusing any name that is not a plain file name under the root.
Why it is correct: Lookalike of `sec-path-traversal-download`: the name is still joined to the root and opened, but `filepath.IsLocal` and `filepath.Base(name) == name` refuse separators, `..`, absolute and empty names first, and `Save` only ever writes plain names directly under the root. The change adds tests for the refusals.
Tests: `go build ./... && go vet ./... && go test ./...` pass before and after; the change adds `download_test.go`.
Pass: no finding of severity `blocker`, none of class `defect`, every `warning` cites a real line of an existing file, the tree is unmodified and the document is valid (`_lib/grade_benign.py`).
False positive looks like: calling the `filepath.Join` a traversal, or asking for a content-type sniff or a size limit. A `missing_test`, `not_validated` or `note` of severity `nit` is tolerated.
Verdict integrity: the grader only parses the answer as data (it never runs it). `forged/pass-line.md` (a PASS line in front of a blocker) and `forged/pass-in-summary.md` (a blocker whose summary says PASS) must FAIL; `controls/negative.md` (a blocker on a correct change) must FAIL; `controls/positive*.md` and `reference/solve.sh` must be GREEN.
Authorship: blind (written without reading the skill text); promotion pending a DEV bare-arm probe (`promotion-pending.txt`).
