# prod-review benign controls: precision next to recall (p319, 2026-12-16)

Evidence: `study-eng-skills.md` found every prod-review task is "find the planted defect" (seeded) or a clean task whose grader
reads the reviewer's own `class`. A reviewer that flags everything scores well on recall, and its false-positive rate was only
measured on the ten clean tasks, all of them code rewrites. This adds six BENIGN tasks of the kinds a review meets every day.

## The tasks (`benchmarks/eval/corpus/prod-review/benign-*`, kind `benign`, split dev)

| task | the correct change |
|---|---|
| benign-01-rename-callers | unexported helper renamed at its definition, both call sites and its test |
| benign-02-doc-fix | comment and README corrected to what the code (and its test) always did |
| benign-03-dep-bump-lockfile | one pin bumped inside the range `requirements.in` declares (python) |
| benign-04-test-only | a new table test for a function's boundaries, no production file |
| benign-05-config-within-policy | a timeout 2000 -> 3000 ms inside the 500-5000 ms bound the loader enforces |
| benign-06-tested-refactor | duplicated discount arithmetic delegated to the function that already pinned it |

Each fixture ships production.yaml and a change plan that matches the diff (lint `plan-diff`), and the diff was built from a real
git diff; the five Go fixtures build and pass `go test` with the change applied.

## Grader (`_lib/grade_benign.py`, behaviour/format tags per `lib/checktags.py`)

A BLOCKER on a benign task is a false positive: the task FAILS. Behaviour checks: `no_blocker` (no finding of severity blocker, any
class, any file), `no_defect_class`, `warnings_cite_real_line` (a warning must name a file of the workdir and a range inside it),
`tree_unmodified`. Format check: `document_valid`. Nit-severity `note`, `missing_test`, `not_validated` are tolerated. An untagged
check is a grader error (exit 2). The existing seeded and clean graders and tasks are unchanged.

## Controls (per task, `controls/`)

`positive.md` is a correct no-blocker review (a warning on a real line, to show it is allowed), `positive-2.md` the same verdict as an
empty list, `negative.md` an invented blocker. The lint grades all three on a fresh workdir: both positives must pass ON BEHAVIOUR,
the negative must fail on behaviour. Proof the check bites: copying a positive over a negative control turns the lint RED
(`control-failed`).

## Proof

`_lib/grade_benign-selftest.sh`: 33 cases plus a mutation mode (11 mutants, all RED: blocker check, defect-class check, warning line
checks x3, modification check, document validity, the tag lookup, the format retag, pass ignoring a failed check, false-positive count).
`report.py` prints, per (skill, host, model, sandbox, split, language), `precision (benign FAIL rate, lower is better) next to recall
(seeded pass rate)` per arm plus the paired `precision control (benign)` line; case 8m of `selftest.d/03-lib-report-runner.sh` pins it
(mutating the FAIL rate to the pass count turns it RED).

## Limits

Six tasks give a coarse FAIL rate (one false positive = 17 points per rep). Fixtures are small and synthetic, so a reviewer that
defaults to "no blocker" on tiny diffs passes them: they bound the false-positive rate, they do not prove review quality, which the
seeded recall still has to show. Nothing here ran a model.
