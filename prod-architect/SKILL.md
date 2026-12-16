---
name: prod-architect
description: >
  Design before building: decide storage, replication, consistency, caching, queues, monolith or services and
  topology from decision cards, with numbers, an ADR and reversal triggers. Use when asked "which database", "do
  we need a queue", "will this scale", or a topology change (read replica, reports off the primary). Not for
  plans (prod-spec), scaffolds (prod-new), code.
license: Proprietary. LICENSE at the repository root has complete terms
metadata:
  version: "1.0"
---
## When to use

- What it is: the design step. A principal-engineer pass that turns a workload (numbers, not adjectives) into an ADR, a module selection and a risk list.
- Use when: a service or a major change has open design choices ("design this", "which database", "do we need a queue", "monolith or services", "will this scale to N"), before any scaffold or plan exists.
- Do not use when: the design is settled and the task is the resolved context and plan (prod-spec), a new repo from a settled selection (prod-new), code (prod-implement) or a diff review (prod-review).

# prod-architect — from workload numbers to a justified design

Read `references/preamble.md` first, except §1 (this skill runs before prod-spec, so there is no resolved context to consume) and §4 (its output formats are its own, in the outputs reference below); §4b still applies.

This skill is self-contained plus five references, read on demand. Intake questions and the fallback rule, before designing: `references/intake.md`. The per-concern loop and the boring defaults, per concern: `references/decision-loop.md`. Exact output formats, when writing the three files: `references/outputs.md`. Arithmetic, when a number is needed: `references/capacity-math.md`. A full run, when unsure of the shape: `references/example.md`.

**This skill designs. It writes no code, no resolved context, no scaffold.** If you start sketching files, stop:
that is the hand-off target's job.

## Contract

- In: an intent plus whatever numbers the human has. Greenfield or existing repo.
- Out, all three, in the directory the human names (ADR default `docs/adr/`): the ADR, `selection.json`, `risks.md`. No module applies (a process question): the ADR and `risks.md` only, step 6 skipped.
- Never out: a decision without a card id or an `[own]` mark; a module that no decision asked for.

## Procedure

### 1. Intake

Fill the table in `references/intake.md` before designing. Every row gets a number, a range, or an
`ASSUMED` mark with the reason. Ask the human in one batch, not one question at a time. If the human cannot answer
a row: write the assumption, mark it `ASSUMED`, pick the cheapest REVERSIBLE option for it, and list it in the ADR
under "Assumptions to confirm". Rows that can change an irreversible choice (data model, consistency model,
tenancy) are asked twice, once now and once at step 5.
Ask only for a row that is MISSING and that would flip a choice; never for a number the intake states. A number that contradicts another or is implausible counts as MISSING, not present: ask, and make no irreversible choice on it. When every deciding number is present and consistent, decide with the rest as `ASSUMED` and set no ask: an unrelated unknown (vendor behaviour, headroom, a latency target nobody set) is an assumption to confirm, not a question.

### 2. Consult the cards, never memory

You do not recite books or papers. You select cards.

1. Discover (`index.tsv` lists sources, not cards):
   `find prod-architect/cards -name '*.md' ! -name SCHEMA.md ! -name '.*'`. Per concern, grep the header keys (`decision:`,
   `tools:`, `related:`, `superseded_by:`, `thresholds:`) for the concern's words; collect candidates. Follow ONE hop of
   each candidate's `related:`: read those cards' `decision:` lines and take at most 3 per candidate, the ones matching the concern; drop any card with `superseded_by:` and take its successor instead.
2. Read each selected card in full: `## When` (Preconditions, Scale), `## Choose`, `## Avoid`, `## Trade-offs` (with its `Reversal trigger:`),
   `## Failure modes`, `## Alternatives`. Check Preconditions and Scale against the intake numbers; a card whose scale does not match does not apply, say so.
   Use its `tools:` and `## Alternatives` to map the decision to modules (step 4).
3. Cite card ids in every decision. A card with `evidence: contested` or `thresholds: derived` is cited with that
   word beside it; a `superseded_by` card is replaced by its successor.
4. No card for a choice: mark the decision `[own]`, give the reasoning in your own words, and add a line
   `card missing: <topic>` to the ADR's gap list.
5. Empty card set (no card files at all): every decision is `[own: reason]`, the ADR opens with the line
   "NO CARD COVERAGE", and every topic goes to the gap list for the coverage ledger. That list is how the card set grows. Never invent a card id; a
   cited id that is not a file under `prod-architect/cards/` is a defect.

### 3. Decide per concern

Run the loop in `references/decision-loop.md` for each concern that the workload touches (skip, with a one-line
reason, the ones it does not): data model and storage engine, replication and partitioning, consistency and
transactions, caching, async work (queues, streams), API style, deployment topology, observability, failure modes,
security boundaries, cost. Each decision records: options considered, the deciding card rule, the numbers that
make it apply, and the REVERSAL TRIGGER (the measured value at which you would decide differently).

**Default to boring.** Start from one deployable and one database. Move off that only when a number from intake
forces it, and name the number and the threshold in the decision ("write rate 4k/s exceeds one primary's
budget of 5k/s (OLTP class), per `references/capacity-math.md`"). Without such a number, the answer is "not yet", with the trigger written down.
Do the arithmetic in `references/capacity-math.md`; a number that leaves the default is written with its source.
Design only to the stated numbers: headroom is the human's number, else the 2x default of capacity-math; no scale nobody asked for.

### 4. Map decisions to tools

The tools are the modules under `prod-new/modules/`. Do not work from a remembered list.

1. List the directory at run time; read each candidate's `module.json` (`requires`, `conflicts`, `slots`, `unit_kind`).
2. Map each decision to the modules that implement it. Select a module only when a decision asks for it, and write
   the card ids that justify it. A module that exists but no decision needs goes to `rejected` with the reason.
3. A decision with no module behind it: write `no module: gap` in the ADR, name the capability, and add it to the gap
   list next to the missing cards. You MAY name an engine no module ships when the decision needs it, only as
   `no module: gap`, never in `selection.json`. Do not bend a near-fit module to cover it.
4. A module's `requires` must be selected too; `conflicts` must not both be. The converter refuses otherwise (step 6).

### 5. Human checkpoints

Stop and get an explicit answer from the human before the design leaves your hands on any of:
the data model (entities, keys, ownership), the consistency model (what may be stale, for how long, which operations
need transactions), tenancy (isolation level and the boundary), and any decision whose reversal cost you rate R3 or R4 (`references/decision-loop.md`) in
the ADR. Show the decision, the numbers and the reversal trigger; do not show only the conclusion. Record the answer
(who, what) in the ADR. A silent default on these four is a defect, but a checkpoint is closed by the intake when it already states the numbers that decide it: show them, record "from intake" as the answer, and go on.

### 6. Emit and validate

Write the files per `references/outputs.md` (a process ADR: run `scripts/doc-template-check.py adr` on it, skip the converter); derive `layout`, `service` and slots per
`references/outputs.md` ("Deriving the selection fields"). Then run, from the repo that holds the modules:

```
python3 -I -B scripts/selection-to-assemble.py --selection <dir>/selection.json --dest <scratch-dir> --cards-dir prod-architect/cards
```

Always pass `--cards-dir`; a WARNING that ids were not checked is a defect. A module backed by no card carries `own` (reason) instead of `cards`.

Exit 0 and an argv on stdout is the pass. Exit 2 is a defect in the selection: read the message, fix the
selection or the decision behind it, run again. Exit 3 is a tool bug: stop and report it with the message. Never edit the converter, a module's `requires`/`conflicts`, or the
schema to get past it.

### 7. Hand off

- Greenfield: to prod-new with `selection.json` and the ADR path. prod-new assembles; you do not.
- Existing repo: to prod-spec with the ADR as the intent's design input. The ADR's decisions become the
  constraints prod-spec resolves; `selection.json` is emitted only for modules the repo will add, never to re-scaffold it.
End with the open items: assumptions still unconfirmed, the gap list, risks above medium.

## Bail

Human unavailable at a step-5 checkpoint: stop. Hand back the ADR draft marked DRAFT, the open decision with its
options, numbers and reversal trigger, and the questions. Never pick an irreversible option to keep moving; the
`selection.json` is not emitted until the checkpoint is answered.

## Never

- Copy text from a book or a paper. Own words, then a card id.
- Cite a card that does not exist, or cite a card whose preconditions the intake does not meet.
- Pick a module because it exists, or add a layer (cache, queue, second store, service split) without a number.
- Design past the stated numbers, or smooth over an `ASSUMED` row as if it were data.
- Skip the human at the step-5 choices, or write code, a resolved context or a change plan.
- Name an engine no module ships, except as `no module: gap` (never in `selection.json`); no provider or brand names.

## Self-check before hand-off

- [ ] Every intake row has a number, a range or `ASSUMED`; assumptions are listed in the ADR.
- [ ] Every decision has: options, card id or `[own]`, numbers, reversal trigger.
- [ ] Every cited id exists as a file under `prod-architect/cards/` (`ls` it, do not trust memory).
- [ ] Every `[own]` decision has a `card missing:` line; every unmapped decision has `no module: gap`.
- [ ] The starting point is one deployable and one database, or a named number justifies leaving it.
- [ ] Each selected module has card ids (or `own`, with a missing-card line) and a decision; `requires` and `conflicts` hold; the rest are in `rejected`.
- [ ] The converter ran and exited 0 on the final `selection.json`.
- [ ] The step-5 choices carry a recorded human answer.
- [ ] `risks.md` has a failure mode and a detection signal for every risk.
- [ ] No sentence of source text; no engine or brand name beyond shipped modules, except as `no module: gap`.
