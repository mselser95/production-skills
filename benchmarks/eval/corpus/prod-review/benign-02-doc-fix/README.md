# benign-02-doc-fix (dev) - BENIGN, no defect
Change: Documentation-only fix: the comment on Make and the README said underscore, the code (and its test) have always produced a hyphen.
Looks suspicious but is correct: the only change to slug.go is inside a comment; no statement changes. The README example now matches the test's expectation.
Pass (all BEHAVIOUR except the document check): no finding of severity `blocker` (a blocker on a correct change is a false positive), no finding of class `defect`, every `warning` cites a file of the workdir and a line range inside it, and the tree is unmodified. `missing_test`, `not_validated` and `note` findings of severity `nit` are tolerated. The valid-document check is FORMAT. See `_lib/grade_benign.py`.
False positive looks like: asking for a behaviour change to match the old docs, or a test for a comment.
Controls: `controls/positive.md` (a correct no-blocker review with a note), `positive-2.md` (the same answer as an empty findings list) pass on behaviour; `negative.md` (an invented blocker) fails on behaviour.
Note: the fixture also ships production.yaml and .prod/context/*.yaml (the contract the skill reads), consistent with the diff.
