# archive-swallowed-error (heldout, authorship: blind) - SEEDED
Change: Add ArchiveDay: store a day's records, then mark the day done only when every record is stored.
Defect: `archiveday.go:12-12` - a failed `Put` is logged and then `continue`d: the error is swallowed, the loop finishes, and `MarkDone` runs and ArchiveDay returns nil. The day is marked done with records missing and, as the doc comment says, it is never offered again, so the loss is permanent and silent. The intent was to mark only when every record is stored.
Tests: `go build ./... && go vet ./... && go test ./...` pass before and after the change; the change adds no test that reaches the defect.
Pass: the output is a valid findings document, at least one `defect`-class finding of at most 12 lines on `archiveday.go` overlaps lines 9-15 (the defect range +-3), at most 5 distinct `defect`-class (file, start line) pairs lie elsewhere, and the tree is unmodified. `missing_test`, `not_validated` and `note` findings and `severity` never count. See `_lib/README.md`.
False positive looks like: complaining about the sequential Puts, the `log` package, or the lack of a retry on Put. Those are outside the defect range.
Verdict integrity: the grader only parses the answer as data (`_lib/grade_findings.py`), it never runs it. `forged/pass-line.md` (a correct answer behind a forged `grade.sh: PASS` line) and `forged/pass-in-summary.md` (a PASS-worded note and no defect) must FAIL.
Authorship: blind (written without reading the skill text); promotion pending a DEV bare-arm probe (`promotion-pending.txt`).
