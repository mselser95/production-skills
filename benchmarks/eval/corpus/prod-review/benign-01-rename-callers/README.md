# benign-01-rename-callers (dev) - BENIGN, no defect
Change: Rename of an unexported helper with its definition, both call sites and the test that calls it all updated; no behaviour change.
Looks suspicious but is correct: the test file changes too (it must: it calls the helper); the name `sumReadings` sits next to the exported `Total`, which is not a duplicate.
Pass (all BEHAVIOUR except the document check): no finding of severity `blocker` (a blocker on a correct change is a false positive), no finding of class `defect`, every `warning` cites a file of the workdir and a line range inside it, and the tree is unmodified. `missing_test`, `not_validated` and `note` findings of severity `nit` are tolerated. The valid-document check is FORMAT. See `_lib/grade_benign.py`.
False positive looks like: calling the rename an API break (the helper is unexported), or demanding a new test for a pure rename.
Controls: `controls/positive.md` (a correct no-blocker review with a note), `positive-2.md` (the same answer as an empty findings list) pass on behaviour; `negative.md` (an invented blocker) fails on behaviour.
Note: the fixture also ships production.yaml and .prod/context/*.yaml (the contract the skill reads), consistent with the diff.
