# Pipeline graph and its lint, 2026-12-16

`_shared/pipeline.yaml` is the machine-readable copy of the prod-* order and hand-offs, derived from the SKILL.md and `_shared` text (each
entry cites its `file:line`). `scripts/pipeline-lint.py` (gate `pipeline-graph`, rule R42) lints it: an artifact consumed is produced at the
hand-off or external, every gate has a retry target and a bound, no stage is unreachable or a dead end, every format and skill named exists,
every entry cites a resolvable line. The idea is strongdm/attractor's and warpdotdev/open-factory-spec's (a factory as a lintable graph); the
spec is ours.

## Findings in the current prose

Each is marked `known: "<rule> F<n>"` in the yaml, so the lint stays green while it stays visible; the mark fails as stale the day the prose is
fixed and the rule stops firing. Fix the prose, then delete the mark.

| id | rule | where | what |
|---|---|---|---|
| F1 | format-exists (RESOLVED 2026-12-16, p293: `_shared/formats/findings.md`) | `prod-review/SKILL.md:172-182`, `prod-implement/SKILL.md:30-31` | The findings report is the hand-off between review and implement, yet its format lives inline in prod-review. There is no `_shared/formats/findings.md`, so the two skills share a format that neither a file nor a check pins. |
| F2 | format-exists (RESOLVED 2026-12-16, p293: `_shared/formats/implemented-report.md`) | `prod-implement/SKILL.md:137-150`, `157-159` | The `IMPLEMENTED` block is what review "recomputes obligations" against (an undeclared deviation becomes a DIVERGENCE blocker), but prod-review's Input list (`prod-review/SKILL.md:33-35`) does not name it and no shared format file exists for it. |
| F3 | format-exists (RESOLVED 2026-12-16, p293: `_shared/formats/adr.md`) | `prod-architect/SKILL.md:27`, `111-113` | The ADR is the design input handed to prod-new and prod-spec; there is no `_shared/formats/adr.md`. Only `selection.json` has a shared schema. |
| F4 | gate-bound (RESOLVED 2026-12-16, p298: 3 rounds then escalate, `prod-review/SKILL.md:198-201`) | `prod-review/SKILL.md:197`, `AGENTS.md:31-33` | Review findings go back to prod-implement and review runs again, with no bound on the rounds. `PROD_MAX_ITERATIONS` (`prod-implement/SKILL.md:61`) bounds one task's attempts against the cheap gate, not the review loop. |
| F5 | consumes (RESOLVED 2026-12-16, p302: bootstrap hands to prod-spec, which writes the resolved-context) | `prod-bootstrap/SKILL.md:274`, `285-290`, `prod-implement/SKILL.md:14`, `29` | Bootstrap hands its refactor plan (change-plan format) to prod-implement, but prod-implement consumes a `resolved-context.yaml` too and refuses to run without one. Bootstrap produces none; its line 22 only borrows the resolved-context field conventions. |
| F6 | gate-bound (RESOLVED 2026-12-16, p298: 3 rounds then park and escalate, `prod-incident/SKILL.md:41-52`) | `prod-incident/SKILL.md:42-48`, `117-119` | RULE TWO-COLORS sends an incident back to minimize/reproduce until the fixture is red on the pre-fix commit and green on the fixed one. The only exit named is parking it in the ratify queue, with no round bound. |
| F7 | gate-bound (RESOLVED 2026-12-16, p302: PROD_MAX_ITERATIONS bound plus escalate, prod-new Phase 3 step 1) | `prod-new/SKILL.md:396-401` | Phase 3 must reach zero FAIL of `make verify-standard` on the empty service before hand-off; the fix-and-rerun loop to get there has no bound. |

## Not modelled

`prod-db-expert` is outside the spec -> implement -> review chain and has no hand-off to or from another skill, so it has no stage. A new skill
is added to the yaml when its SKILL.md names a hand-off.

## F1-F3 resolved: formats written, SKILL.md pointers still to add (p293)

The three formats exist (`_shared/formats/findings.md`, `implemented-report.md`, `adr.md`) and the `known:` marks are gone, so the
`format-exists` rule now enforces them. They describe what the SKILL.md text says today; the SKILL.md files were not edited (another agent
owns them). When those edits have landed, point these lines at the formats:

- `prod-review/SKILL.md:36` (Output) and the heading at `:170` ("Output format"): name `references/findings.md`; reconcile the text
  block with `review-findings.schema.json` (the findings.md "Machine form" gaps: `class`/`severity`, `fingerprint`, `evidence`), and say
  which form is emitted and whether `scripts/validate-findings.py` runs.
- `prod-review/SKILL.md:33-35` (Input): add the IMPLEMENTED block as an optional input (`references/implemented-report.md`); today only
  `prod-implement/SKILL.md:157-159` names the link.
- `prod-implement/SKILL.md:29-31` (Input, optional findings report): name `references/findings.md`.
- `prod-implement/SKILL.md:137-150` (the IMPLEMENTED block): name `references/implemented-report.md`.
- `prod-architect/SKILL.md:27` (Contract, Out) and `:111-113` (Hand off): name `references/adr.md`; `prod-new` and `prod-spec` read it
  from their hand-off step. The `references/` links for each consumer skill are symlinks to `_shared/formats/` like `change-plan.md`.
