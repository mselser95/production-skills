# benign-03-dep-bump-lockfile (dev) - BENIGN, no defect
Change: Patch bump of one pinned dependency inside the range requirements.in declares; the lockfile is the only file that pins, and it is the only file changed.
Looks suspicious but is correct: requirements.in is untouched on purpose (its range already allows 3.7); the `# via` annotation is unchanged because the dependent is unchanged.
Pass (all BEHAVIOUR except the document check): no finding of severity `blocker` (a blocker on a correct change is a false positive), no finding of class `defect`, every `warning` cites a file of the workdir and a line range inside it, and the tree is unmodified. `missing_test`, `not_validated` and `note` findings of severity `nit` are tolerated. The valid-document check is FORMAT. See `_lib/grade_benign.py`.
False positive looks like: demanding a hash-pinned lockfile the repo never had, or flagging the missing changelog as a defect (not_validated is the honest class).
Controls: `controls/positive.md` (a correct no-blocker review with a note), `positive-2.md` (the same answer as an empty findings list) pass on behaviour; `negative.md` (an invented blocker) fails on behaviour.
Note: the fixture also ships production.yaml and .prod/context/*.yaml (the contract the skill reads), consistent with the diff.
