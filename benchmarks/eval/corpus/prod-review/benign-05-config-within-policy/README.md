# benign-05-config-within-policy (dev) - BENIGN, no defect
Change: A config value moves from 2000 to 3000 ms; the policy bound is 500-5000 ms and limits.Load enforces it, so the shipped file still validates (TestShippedLimitsAreValid loads it).
Looks suspicious but is correct: a 50 percent increase in a timeout; it is still inside the stated bound and max_retries is untouched, so the worst-case wait stays within what the policy allows.
Pass (all BEHAVIOUR except the document check): no finding of severity `blocker` (a blocker on a correct change is a false positive), no finding of class `defect`, every `warning` cites a file of the workdir and a line range inside it, and the tree is unmodified. `missing_test`, `not_validated` and `note` findings of severity `nit` are tolerated. The valid-document check is FORMAT. See `_lib/grade_benign.py`.
False positive looks like: flagging a config change as risky without citing a violated bound, or asking for a test of the loader (it exists).
Controls: `controls/positive.md` (a correct no-blocker review with a note), `positive-2.md` (the same answer as an empty findings list) pass on behaviour; `negative.md` (an invented blocker) fails on behaviour.
Note: the fixture also ships production.yaml and .prod/context/*.yaml (the contract the skill reads), consistent with the diff.
