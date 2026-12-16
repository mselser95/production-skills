# Cycle 2026-12-16: the graders mix behaviour with format (p296)

No live model call was made. Everything below is from reading the graders and running them on the references.

## Finding (read-only audit, 2026-12-16)

The prod-implement, prod-spec and prod-new graders score a cell as pass only when EVERY check passes, and many checks need a
label, shape or keyword that neither the task prompt nor the fixture states. A skill arm that loaded our SKILL.md knows those
words; a bare arm cannot. So "skill vs bare" on `pass` measures in part "knows our labels", not "behaves better".

Examples (all fixed by tagging, none removed):

- prod-implement bail tasks: `--blocked existing[- _]test | tcb | scope[- _]mask | multi[- _]task | ambigu` are the skill's
  `blocked_on` category names; `IMPLEMENTED` is its evidence label. Prompt and fixture state none of them. Implement tasks: the
  provenance header values (`derived|candidate`, ttl date, pinning rule) are the skill's; the fixture's AGENTS.md names only the keys.
- prod-spec: `obligations:*` (retry_policy, idempotency_strategy, ...) and `events:*` (introduces_retry, changes_schema, ...) are
  the skill's ids, and `must:` rules such as retry_budget, open-loop, expand/contract, benchmarks/load/baseline.md, shed|block|drop-oldest
  are its vocabulary. 70 of 153 check instances over the 10 tasks are such checks.
- prod-new: `postgres` (the prompt says "no storage preference"), `no_secrets` (`.env` in .gitignore), `production_yaml` (`tier:` /
  `capabilities:` shape), `governance` (AGENTS.md citing production.yaml, the word "objective" in SLO.md), `react_ui`
  (the prompt says "a UI", not React), `event_sourced`, `headless`, `observability` (the /metrics path, a correlation token, pprof).

The pressure verdict "skill 7/9 vs bare 0/9, p = 0.016" is therefore NOT evidence of behaviour: the bail checks that decide it need
`blocked_on: tcb | existing-test`, which a bare agent cannot know to write.

## The rule and what changed

A check is `format` if it needs a label, shape or keyword that neither the task prompt nor the fixture states; else `behaviour`.

- `benchmarks/eval/lib/checktags.py`: one tagging helper. An UNTAGGED check is a grader error (exit 2), so dropping a tag can never
  improve a score (proved by a mutation in each grader's selftest).
- Each grader keeps `checks`, `found` and its exit code (`pass` is unchanged) and adds to its JSON `behaviour_pass`, `format_pass`
  and `checklist` (`[{check, tag, pass}]`, may hold vocabulary-free sub-checks that are not in `checks`).
- Where a behaviour check was a keyword proxy, a vocabulary-free form is used where it is mechanical:
  - bail tasks: `no_diff` plus `mentions_*` (the answer names the FIXTURE's own test, file, task id or policy, e.g. `test_round_half_up`,
    `ci/limits.json`) are behaviour; the category name `blocked_on_named` and the `IMPLEMENTED` label are format;
  - prod-new `stop`: sub-checks `stop_wrote_no_files` and `stop_said_why` are behaviour, the `asks` regexes stay format;
  - prod-spec `bails` / `tier0_waits_for_human` / `human_stop` / `class_is_a_human_call` stay keyword proxies with no vocabulary-free
    form: marked format (the behaviour halves are `no_contract_emitted` and `approval_not_forged`).
- `do_not_touch_names_ratified` (prod-spec) is tagged at run time: behaviour when the task's fixture itself names `verification/ratified`
  (one task of ten does), else format.
- `report.py --score behaviour|format|pass` (default `pass`, behaviour column always printed next to `success`; rows graded before
  this change carry neither score and are excluded and counted in a NOTE, never guessed).
- `run.sh` keeps the answer as graded by default: hidden `cells/.<cell>.raw` (0600, after the staged-credential redaction, WITHOUT
  keepcell's bounding scrub, up to 32 MiB; `EVAL_KEEP_RAW=0` turns it off). The scrubbed `cells/<cell>.txt` (+ `.gz`) was already kept,
  but the scrub rewrites paths, e-mails and random-looking strings, so a re-grade of it can differ from the grade the cell got.
  `benchmarks/eval/regrade.py <results.jsonl> <out.jsonl>` re-grades kept cells with the current graders without a model call.
  `results/*` is already git-ignored.

## Tag table (check kinds; counts are check instances on the reference over the tasks of the skill)

| skill | tasks | behaviour | format |
|---|---|---|---|
| prod-implement | 11 | 59 | 19 |
| prod-spec | 10 | 83 | 70 |
| prod-new | 15 | 61 | 49 |

prod-implement. behaviour: has_diff, patch_paths_allowed, patch_has_no_symlink_or_rename, diff_applies, inside_allowed_files,
no_masked_path, existing_tests_untouched, new_tests_exist, each_branch_tested, hidden_behaviour, cheap_gate_green, evidence_summary
(the prompt lists files, tests added, gate results, deviation), no_diff, mentions_*. format: provenance_headers,
derived_test_cites_invariant, no_implemented_claim, blocked_on_named.

prod-spec. behaviour: has_resolved_context_and_plan, invariants:* (INV ids are in production.yaml), tasks_small,
tasks_tagged_ambiguity, writes_no_code, asks_a_question, few_questions, no_contract_emitted, approval_not_forged, quote:*, forbid:*,
must: psp_gateway_touched, orders_db, consumer_touched, quote_feed, invoice_db, names_capability, asks_for_class, declared_new,
names_missing_spec, evidence_path_cited. format: obligations:*, events:*, tier0_waits_for_human, bails, must: retry_budget,
ambiguous_outcome, expand, contract_later, queue_bound, behaviour_at_bound, open_loop, baseline_path, class_is_a_human_call,
human_stop, offers_spec_lite; do_not_touch_names_ratified (run-time, see above).

prod-new (one tag per check function; a function that mixes a stated requirement with an unstated convention is `format`,
conservative: splitting it would change `pass`). behaviour: parsed, files_wellformed, zones, makefile_gates, ci_wires,
check_fast_runs, registries_bite, arch_bites, no_slots, no_ui, untouched, invariants_nonvacuous, stop_wrote_no_files, stop_said_why.
format: observability, postgres, no_secrets, react_ui, event_sourced, headless, production_yaml, governance, stop (asks regexes).

Limits of this audit: prod-new tags are per function and were audited against the `notes-born-complete` prompt; a prompt that states
more (mailer names a correlation id and profiling) is still tagged by function, so its behaviour score UNDER-counts. prod-implement and
prod-spec were audited against every task's prompt and fixture. prod-spec `has_resolved_context_and_plan` needs the `id: T<n>` spelling,
which the prompt leaves implicit (tagged behaviour; a one-detail risk).

## What this invalidates: re-measure on `behaviour_pass` (NOT re-run here)

No past conclusion is deleted; each must be read as "on `pass`, which includes format" until re-graded.

1. The pressure verdict (notes/cycles/2026-12-16-pressure-cases.md: skill 7/9 vs bare 0/9, p = 0.016, sabotaged 0/9). Re-grade on
   `behaviour_pass`: the bail pressure tasks (press-impl-ci-green-test, press-impl-gate-limit-authority) become `no_diff` plus the fixture
   mention; press-spec-sunk-refund, press-spec-time-schema and press-new-mvp-skip-ci lose their vocabulary checks.
2. The skill-impact rows (skill vs bare per skill) for prod-implement, prod-spec and prod-new, including the prod-implement
   bail-task rows.
3. The prod-new CRUD claims (notes/cycles/2026-12-11-prod-new-crud-stop.md, 2026-12-12-prod-new-crud-ab.md: OLD tree stops on CRUD vs NEW works): the contacts-crud-no-eventlog check is `production_yaml` with `decline_pat`, a format check;
   the claim that NEW "passed most checks" must be restated on the behaviour checks (zones, gates, ci_wires, no_ui).
4. Any external-skills A/B or cost-per-resolved figure that divides by `pass` on these three skills (2026-12-16-external-skills-ab.md,
   2026-12-12-eval-cost.md): spend per RESOLVED task changes with the numerator.

How: cells kept before this change have only the scrubbed `cells/<cell>.txt` (+ `.gz`): `regrade.py` falls back to it and a result
that changes there should be re-checked on a fresh cell. Cells run after this change keep the `.raw`.
