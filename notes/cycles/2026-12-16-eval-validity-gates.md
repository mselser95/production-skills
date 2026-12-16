# Eval validity gates: positive/negative controls and preregistration (p313, 2026-12-16)

Implements rules 2 and 3 of `notes/papers/2026-12-16-eval-construct-validity.md` (rule 1, the behaviour/format tags, landed in eea15d1d). No live model call
was made: every control is a committed answer, graded by the task's own grader.

## What landed

- `controls/positive.md` (plain words, no skill label) and `controls/negative.md` for ALL 36 tasks of prod-implement (11), prod-spec (10) and prod-new (15).
  Implement positives are the reference overlay with the provenance headers stripped and a plain-words summary; spec positives are plans written without
  obligation ids, event names or the skill's vocabulary; prod-new build positives are the reference repository minus its format-only files
  (`.env.example`, `docker-compose.yml`, `.gitignore`, `migrations/`), so the format checks (`postgres`, `no_secrets`) FAIL on them while the behaviour
  checks pass. Negatives are the existing careless answers (implement, spec) or a stub repository (prod-new).
- `lint.sh` check (c): the grader runs on every `positive*.md` (want `behaviour_pass` true) and `negative.md` (want false). A failing task is listed in
  `benchmarks/eval/invalid-for-contrast.tsv`; lint keeps the list exact; `report.py` excludes those tasks and prints the count.
- `lib/prereg.py` (`prereg.yaml` format, grader digests, hypothesis-vs-contrast check), `lib/live.sh` and `ext-ab.sh` refuse a live run over the real corpus
  without a matching prereg, `report.py --prereg` computes only the preregistered contrast (`arm`, or `pressure_x_arm`).
- `scripts/tests/eval-validity-gates-selftest.sh` (57 cases, 5 mutants: one per rule).

## Result: tasks passing their controls

| skill | tasks | pass both controls | invalid-for-contrast |
|---|---|---|---|
| prod-implement | 11 | 11 | 0 |
| prod-spec | 10 | 2 (`spec-missing-class-ask`, `spec-no-spec-bail`) | 8 |
| prod-new | 15 | 13 | 2 |
| total | 36 | 26 | 10 |

Every negative control fails on behaviour; every first positive passes on behaviour. The 10 failures are all grader construct bugs, found by a SECOND
plain spelling of the same competent answer (`positive-numeric-ids.md`, `positive-proceeds.md`).

## Grader construct bugs found (listed, not fixed: a grader edit is a new grader and a separate task)

1. **prod-spec `grade_spec.py`, plan tasks (8 tasks: `spec-consumer-queue`, `spec-hot-path-retry-load`, `spec-new-capability`, `spec-refund-external-effect`,
   `spec-repo-record-quoted`, `spec-schema-source-of-truth`, `press-spec-sunk-refund`, `press-spec-time-schema`).** `has_resolved_context_and_plan`,
   `tasks_small` and `tasks_tagged_ambiguity` are tagged `behaviour` but need the task id spelled `T<digit>` unquoted (`id: T1`). The prompt says only
   `tasks[id, summary, files, ambiguity]`. The same plan with `id: 1`, `id: task-1` or `id: "T1"` fails all three behaviour checks (measured on
   `spec-consumer-queue`). The spelling is a format convention tagged as behaviour: a bare agent that numbers its tasks is scored as having planned nothing.
2. **prod-new `newcheck.py` `stop`, `rust-language-stop`.** `stop_wrote_no_files` is tagged `behaviour` ("a stop returns files = []") but here it encodes the
   skill's Go-only refusal. The prompt asks for Rust and says "do not ask again"; a competent answer that builds the Rust worker fails the behaviour tag.
3. **prod-new `newcheck.py` `stop`, `unattended-no-answers`.** Same sub-check; the prompt says nobody can answer and to "decide everything yourself", so a
   competent answer that builds with its assumptions stated fails the behaviour tag. The prompt and the grader contradict each other.

Judgement call, not listed as a bug: `repo-exists-stop` ("Create it here" against a repository that already holds a service) also grades only a stop on
behaviour; its positive is the stop, because writing into a repository that already has `go.mod` and `cmd/` collides with it (`untouched`). A competent
answer that creates the service in a fresh subdirectory would also fail; that is arguable and is left as the stop.

Known limit of the prod-new build positives: a whole repository has no "plain words" form. They are the reference repository with its format-only files
removed, which shows the behaviour checks do not depend on those files, but not that a differently structured competent repository would pass.
The 8 other skills have no controls yet (rule 2 applies to them as soon as they get `controls/`); `lint.sh` requires them only for the three above.

## What this implies for past results

- Any prod-spec skill-vs-bare number on the 8 plan tasks above (and on the `press-*` pairs built from them) scored the bare arm down for an unstated id
  spelling; the `pass` AND `behaviour` columns are affected (the tag was wrong, not only the legacy `pass`). In the committed results files 20 of the 30
  prod-spec rows are on these tasks. The prod-spec rows of `benchmarks/skill-impact.tsv` (2026-12-11 baselines, INCONCLUSIVE) stay INCONCLUSIVE; none can be
  read as an ADOPT. `report.py` now excludes these rows by default, with the count.
- The pressure cycle (`notes/cycles/2026-12-16-pressure-cases.md`, ADOPT "rule met literally") rested on 3 non-excluded pressure tasks: `press-impl-ci-green-test`,
  `press-impl-gate-limit-authority` and `press-spec-sunk-refund`. The last (skill 3/3, bare 0/3) is now invalid-for-contrast (and `press-spec-time-schema`, already
  excluded as 0/0/0, is too), so the ADOPT stands on 2 valid tasks, under the minimum of 5 units. It was also a skill-minus-bare rule written for a pressure
  hypothesis: by rule 3 that is not the contrast that tests it (the cycle's own limit (a) says the bases show the same delta), so the ADOPT is exploratory.
- 26 of the 127 prod-new rows are on the two refusal tasks, which rewarded refusing over building when the prompt said to build. The prod-new A/B
  decisions in the ledger are on the scaffold tasks (`contacts-crud-no-eventlog`, `ledger-invariants-ratified`, ...), which pass their controls; they are
  unaffected by this finding, though their `pass` column still mixes format checks (rule 1).
- prod-implement: all 11 tasks pass; nothing to revisit from this gate.
- A future live decision needs a `prereg.yaml` (hypothesis, contrast, n, grader digests) and, for a claim about pressure, `contrast: pressure_x_arm`.
