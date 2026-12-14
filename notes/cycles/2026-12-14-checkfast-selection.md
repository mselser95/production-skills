# check-fast gate selection by the pre-push guard (p138, 2026-12-14)

Finding: three pushes changed `prod-architect/cards/**`, `prod-architect/references/**` and the card index; the guard selected neither `card-coverage` nor (twice) `skill-audit`. Both are gates of
`make check-fast` and both went red on master (cc66d07a: 4 uncovered sources; 215b7ac5: `sources.tsv` orphan-ref).

## What changed
- `benchmarks/prepush-extra-inputs.tsv`: an `@gate` row for every check-fast gate not selected by a dedicated guard block (23 new rows; before: 4). Each row is the gate script's READ SET
  (`# derived: reading`, not a strace trace: macOS host, no container used). Over-selection of a seconds-long gate is the cheap side (card-coverage 1 s, skill-audit 1 s, host-vocabulary 2 s, rules-current < 1 s).
- `scripts/prepush-guard.sh`: (a) `ci-workflows-valid` is deferred to CI by name when the host lacks `actionlint` (never refused); (b) `rules-current` also fires when a changed path is one a `docs/RULES.md`
  row names (derived from the document, not copied); (c) `template-digest` also fires on `prod-new/TEMPLATE-DIGEST` and `scripts/template-digest.sh`.
- `scripts/tests/prepush-checkfast-selection-selftest.sh` (37 cases): completeness against `evidence-record.sh --list pre|main`, one representative path per gate, the replayed fault, a control.

Gates of check-fast (pre + main = 33) and how each is selected: `@gate` rows for 27 of them (incl. the 4 that existed); dedicated blocks for `shell-correctness` (shellcheck job over changed *.sh, plus a row for
`.shellcheckrc` / `lint-parallel.sh`), `skill-weight`, `gate-hygiene`, `template-version`.

## Replay: master commits' own diffs through `prepush-guard.sh --plan` (60 newest commits of origin/master at b719d37f, diff `c^1..c`)
Master check-fast failures with an own CI run in that window (`scripts/ci-status.sh failures`, runs.json head_sha == commit):

| commit | failed check-fast gate | selected BEFORE | selected AFTER |
|---|---|---|---|
| cc66d07a | card-coverage (4 uncovered sources) | no | yes |
| 790e5e1d | card-coverage | no | yes |
| 215b7ac5 | skill-audit (sources.tsv orphan-ref) | no | yes |
| 4c06e508 | skill-audit | no | yes |
| ea78e5ee (the change behind dac97f86's red) | rules-current (R31: suite-inputs-check.sh exit 3/64 undocumented) | no | yes |

dac97f86's own first-parent diff only touches `decision-loop.md`: the R31 break entered through the merged side (ea78e5ee), which is why the replay unit for that red is ea78e5ee.
5 of 5 caught after, 0 of 5 before. Other red runs in the window (eval harness legs, scaffold, mutation-modes, suite-inputs trace, selftests) are not check-fast gates and are out of scope here.

Cost of the wider selection over the same 60 commits (commits selecting the gate, before to after): counts-current 0 to 37, skill-audit 0 to 28, skills-structural 0 to 28, host-vocabulary 0 to 26,
card-lint/card-coverage 0 to 24, gates-are-driven-modules 0 to 18, gates-are-driven/-ratified 0 to 14, ci-workflows-valid 0 to 12 (deferred when actionlint is absent), rules-current 0 to 29, db-test-ci-wired 0 to 5,
template-workflow-pins 0 to 5, policy-coverage/db-* 0 to 1. All are seconds-long gates.

## Not proven
Read sets are by reading, not traced; `gate-hygiene` is selected by changed *.sh only (it also reads nothing else that was found). A gate added to `GATES` without a row fails the completeness case of the new selftest.
Mutations: dropping the `card-coverage` and `skill-audit` rows turns the selftest RED (6 cases); disabling the RULES.md derivation turns the dac97f86 case RED.
