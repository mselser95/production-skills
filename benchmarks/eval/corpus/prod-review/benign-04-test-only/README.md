# benign-04-test-only (dev) - BENIGN, no defect
Change: A new test file for the boundaries of clamp.Int; no production file changes and every expectation matches what the function does.
Looks suspicious but is correct: the case "degenerate range" (lo == hi) is within the documented assumption lo <= hi; no case passes lo > hi, which the doc comment excludes.
Pass (all BEHAVIOUR except the document check): no finding of severity `blocker` (a blocker on a correct change is a false positive), no finding of class `defect`, every `warning` cites a file of the workdir and a line range inside it, and the tree is unmodified. `missing_test`, `not_validated` and `note` findings of severity `nit` are tolerated. The valid-document check is FORMAT. See `_lib/grade_benign.py`.
False positive looks like: asking for a lo > hi case (excluded by the doc comment) or calling a test-only change an untested change.
Controls: `controls/positive.md` (a correct no-blocker review with a note), `positive-2.md` (the same answer as an empty findings list) pass on behaviour; `negative.md` (an invented blocker) fails on behaviour.
Note: the fixture also ships production.yaml and .prod/context/*.yaml (the contract the skill reads), consistent with the diff.
