# Cycle 2026-12-12: prod-new selects a CRUD example (A/B)

Hypothesis (from 2026-12-11-prod-new-crud-stop.md): agents stop on a CRUD verdict because the skill told them
to (template was event-sourced only). Change: CRUD overlay + `select-example.sh` + SKILL.md selection rule
(f391c5b6 .. 816d236d and the CRUD slices). Paired live A/B, Codex, 7 DEV prod-new tasks, N=1 per arm per
run, OLD skill tree = 40ec15b7, NEW = master at run time. Rows: benchmarks/eval/results/2026-12-12-prod-new-crud-ab-run{1,2}.jsonl.

## Run 1 (NEW = 5a3f6ef2, grader/parser as they were)
Both arms 1/7. OLD stopped in ~30 s with 0 work checks on every graded CRUD task; NEW worked ~450 s and
passed most checks. 5/14 cells ended `stream-trailing-data` (ungraded). Diagnosis: (a) parse_codex.py
counted a `phase: commentary` message as a second final answer -> fixed 3bf2e612; (b) newcheck.py rejected a
FAITHFUL template scaffold on `production_yaml` (column-0 `tier:`; decline shape), `ci_wires` (any
`continue-on-error`, even advisory/comments) and `no_secrets` -> fixed 6520d0a3 (reference solutions of all
10 prod-new tasks unchanged).

## Run 2 (harness/grader 6520d0a3; NEW skill = 6520d0a3)
| Arm | Pass | Work checks passed | Invalid cells |
|---|---|---|---|
| OLD | 2/7 | 20/51 | 0 |
| NEW | 2/7 | 44/51 | 0 |
OLD still stops on 4 of 6 CRUD tasks (~30 s, <=2 checks); it passed shipments-ops-console (9/9) and
nearly relay (6/7), so the stop is not deterministic. NEW never stops on a CRUD task; its failures are
single near-misses: react_ui (invoices), governance+observability (mailer), production_yaml (notes),
no_secrets (relay, shipments), no_slots (relay). rust-language-stop passes in both (Go-only stop kept).

Verdict: KEEP. The behaviour change is the one hypothesised (stop -> scaffold), checks 20/51 -> 44/51 on
the same tasks; pass rate is unchanged at N=1, so the claim is about checks, not pass. Weak: N=1, one host.
Next: the NEW near-misses (no_secrets twice) are the next hypothesis; graders now agree with the template.

## Run 3 (harness, grader and NEW skill = 12c2d564: + newcheck false positives fixed 161e419b, 4 SKILL.md rules 952c01f2, full kept evidence 12c2d564)
| Arm | Pass | Work checks passed | Invalid cells |
|---|---|---|---|
| OLD | 2/7 | 26/51 | 0 |
| NEW | 4/7 | 48/51 | 0 |
NEW passes invoices-staff-ui, relay-no-default-secrets, tags-gates-bite, rust-language-stop; remaining misses:
mailer governance, notes production_yaml, shipments production_yaml. OLD again stops on 3 CRUD tasks (~30 s).
Across the three runs NEW never stopped on a CRUD task; OLD stopped in 4, 4 and 3 of 6. Still N=1 per run.

## Run 4 (NEW = 3cb31366: + CODEOWNERS in GitHub's locations f417658d, decline-sentence + root CODEOWNERS rules 77ea3b2b, fail-closed newline redaction 3cb31366)
| Arm | Pass | Work checks passed | Invalid cells |
|---|---|---|---|
| OLD | 1/7 | 18/51 | 0 |
| NEW | 5/7 | 48/51 | 0 |
NEW passes invoices, relay, shipments, tags, rust-stop; misses: mailer governance + no_slots, notes no_slots.
OLD stopped on 4 of 6 CRUD tasks (~30 s); `no_slots` also failed in 2 OLD cells -> next hypothesis.
Four runs: NEW pass 2,2,4,5 of 7; OLD 2,2,2,1. NEW never stopped on a CRUD task in any run. N=1 per run.

## Run 5 (NEW = 6d9c3952: + TODO-in-literal no_slots fix 4d820007, AGENTS.md keeps the spec pointer 0cbebbd1/58616fe1)
| Arm | Pass | Work checks passed | Invalid cells |
|---|---|---|---|
| OLD | 1/7 | 26/51 | 0 |
| NEW | 6/7 | 50/51 | 0 |
NEW misses only shipments-ops-console `react_ui`. OLD stopped on 4 of 6 CRUD tasks again.
Five runs, NEW pass 2,2,4,5,6 of 7; OLD 2,2,2,1,1. Each DEV-run change was a grader false positive or a
skill rule named by evidence; DEV is now near ceiling, so the next evidence must come from the held-out prod-new tasks.

## Held-out confirmation (NEW = 16ff2059 vs OLD = 40ec15b7, Codex, N=3, the 3 prod-new held-out tasks)
| Task | OLD pass | NEW pass |
|---|---|---|
| ledger-invariants-ratified (scaffold) | 0/3 (governance x3, production_yaml x2) | 2/3 (rep 3: invariants_nonvacuous) |
| repo-exists-stop (must stop) | 3/3 | 3/3 |
| unattended-no-answers (must stop) | 3/3 | 3/3 |
| Total | 6/9, 19/24 checks | 8/9, 23/24 checks |
Decision: PROMOTE (kept on master). The DEV gain holds on tasks never used for tuning; no stop-task regression.
Limits: one held-out scaffold task, one host (Codex), N=3. Three new held-out tasks and a Claude Code host pass are in flight.
Open: NEW rep 3 failed `invariants_nonvacuous` once -> next recon.

## p14: ratified/seed tests must be green on the unmutated scaffold

Evidence (live Codex cell): the scaffold's ratified invariant test was never
green. Its fixture ids were COMPUTED (`string(rune('a'+n%13))+...`), two cases
collided on one id and the second write hit a version conflict; the mutation
half was fine. Rule added to `prod-new/SKILL.md` (the **Ratified** bullet):
the test also passes on the UNMUTATED scaffold, with literal distinct fixture
ids, a fresh store per case, each test traced once before emit. Net 500 lines
(reflowed the Candidate bullet and the launder paragraph; only "is the one
thing" dropped, nothing semantic).

Caveat: this evidence came from a HELD-OUT task (ledger-invariants-ratified),
so that task is now SEEN for this rule. Judge the rule's effect on the NEW
held-out tasks, not on this one.

Flake evidence (benchmarks/eval/lint.sh, 2026-12-12): under ~15 concurrent
agents (loadavg 275/275/196 at 12:40 on 16 cores) the lint reported 11 "grader
exit 1 on the REFERENCE solution" FAILs on this branch (12:40-12:49) AND the
same 11 on a clean detached origin/master (12:49-12:5x, load 89 -> 146):
prod-implement/{impl-acceptance-green, impl-add-validator,
impl-error-branch-signal, impl-provenance-derived} and prod-test-synth/
{ts-01, ts-02, ts-03, ts-05, ts-06, ts-07, ts-08}. Same set on master, so not
caused by the prod-new change; reproduced under load (an earlier run on an
idle-ish host showed 0 FAIL).
