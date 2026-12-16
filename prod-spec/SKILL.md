---
name: prod-spec
description: >
  Turn an engineering intent into a resolved context plus a change plan (tasks) against production.yaml, without
  writing code. Use when starting a task in a repo with a production spec ("plan this change", "break this into
  tasks"); first step of every prod-* change. Not for choosing an architecture (prod-architect), writing code
  (prod-implement), repos without a spec (prod-bootstrap).
license: Proprietary. LICENSE at the repository root has complete terms
metadata:
  version: "1.0"
---
## When to use

- What it is: Orchestrator skill: turns an engineering intent into a resolved context (~30 lines) and a change plan against the repo's production spec, without writing any code.
- Use when: a task is being started against a repo that has a production spec ("prepare the context for X", "plan this change", "resolve what implementing X requires", or as the first step of any prod-* pipeline).
- Do not use when: the user wants code written (that is prod-implement, after this skill has run), wants a PR reviewed (prod-review), or the repo has no production spec at all (bail: the spec-lite file is a prerequisite).

# prod-spec — from intent to contract

Read `references/preamble.md` first. Output formats:
`references/resolved-context.md` and `references/change-plan.md`. If the repo
declares `owning_domain`, also read `references/domain-boundaries.md` before
step 5.

This skill runs on the SESSION model and dispatches per
`references/dispatch.md`: recon sweeps go to `prod-scout` (cheap); the plan's
tasks go to `prod-implementer`/`prod-mechanic` — you think, they execute. Dispatch messages follow `references/dispatch-message.md`.

**This skill writes no code.** Its entire value is that everything downstream
becomes cheap because the ambiguity was resolved here, once, by the expensive
model. If you find yourself sketching implementation, stop — that goes in the
plan's task list for `prod-implement`.

## Contract

- **Input:** the task intent (free text), the target repo checkout, and the
  repo's spec (`PROD_SPEC_FILE` in `config.sh`, default `production.yaml`)
  plus its capability files.
- **Output:** `resolved-context.yaml` + `change-plan.yaml` in the task
  workspace (`PROD_CONTEXT_DIR`), in the exact formats referenced above, and
  — for any change with observable behaviour (`changes_public_api`,
  `introduces_external_effect`, `introduces_state`, a new or changed
  feature) — `acceptance/<feature>.yaml` in the repo, per
  `references/acceptance-spec.md`. Nothing else.

## Algorithm

1. **Read the spec, not the org policy.** Load `production.yaml`
   (`{tier, invariants[], capabilities[]}`); in v0 the capability entries live
   INLINE in that file — a separate capabilities directory is a later
   hardening, not an assumption. If the repo has a context script
   (`PROD_CONTEXT_CMD`), run it and consume its JSON instead of parsing YAML
   yourself.
1b. **Read the repo's own record before you plan.** The newest
   `.prod/evidence/<sha>.json` (ignore `dirty-*`), `benchmarks/*-baseline.md`
   and the last ~20 `git log` subjects are the repo's verbatim memory: which
   gates were red last, what was measured, what the previous plan left open.
   Anything there that touches the intent goes into `constraints` of the
   resolved context as a quoted line with its source path — quoted, not
   summarised (DreamBench-SWE 2608.20664: a verbatim per-repo record is what
   moved the resolve rate; the distilled layer added one case in 180). A repo
   with no evidence record yet is itself a finding for the plan, not a skip.
2. **Map intent → capabilities, existing first.** The question is "which
   declared capability does this touch?", not "what new thing do I build?".
   Only when no declared capability fits, mark `declared: NEW` — that is a
   semantic declaration and a human moment; say so explicitly in the output.
2b. **A capability entry with no declared `class` is not a defaulting case.**
   The resolved-context format requires a class for every touched capability,
   because the class IS the obligation set. Inferring one from the capability's
   id, its package name or what its code appears to do is inventing policy
   (preamble §2) with an extra step. Ask for the class and stop — it is human
   moment (b), the same one a NEW capability triggers.
3. **Pull invariants with over-inclusion.** List ALL ratified invariants of
   every touched service. You do not narrow. If you believe an invariant is
   irrelevant, note it as a comment; narrowing is a human's call.
4. **Derive obligations from class checklists.** For each touched capability,
   read its obligations VERBATIM from `references/tier-policy.yaml` →
   `capability_classes.<class>.obligations`, and its scenario denominator from
   `.scenarios`. Copy the list; do not restate it, summarise it, or work from
   memory of it. You derive; you never invent or skip.

   **This file deliberately no longer paraphrases those lists, and the reason
   is a measured defect rather than tidiness.** Until 2026-08-27 this step
   carried an inline gloss of each class, and the gloss was LOSSY in the two
   places it could least afford to be: `external_effect` was written as
   "timeout, retry policy, failure model, ambiguous-outcome scenarios,
   observability", silently dropping `idempotency_strategy` and
   `reconciliation` — on a refund or payment path, exactly the two obligations
   that stop a retry-on-unknown-state from paying twice — and `source_of_truth`
   was written as "recovery, reconciliation, backup semantics", dropping
   `consistency_semantics`. An agent following this file produced a resolved
   context missing both, which is worse than no contract: it stamps the
   omission with institutional evidence. A restatement of a source of truth is
   a second source of truth, and it decays silently; the policy file is the
   only copy.

   `domain_gateway` derives the same way and only where
   `_shared/domain-topology.yaml` exists (`references/domain-boundaries.md`);
   absent the topology, the class does not apply and its obligations are not
   pulled.

   **Load and overload obligations derive the same way.** Where the repo's spec
   declares a load or capacity obligation, or the task touches a hot path,
   dimensions 25 and 26 add their set: open-loop load evidence, a retry budget,
   a shedding policy, a declared degraded mode. The numbers are not yours to
   pick — they come from `references/tier-policy.yaml`'s `defaults.load_testing`
   and `defaults.overload`, exactly as the class checklists in that same file
   supply the obligations above. A repo with no hot path and no declared load
   obligation pulls nothing here: this is derivation, not a new questionnaire.
5. **Detect semantic events** in what the task will require:
   `introduces_dependency`, `introduces_state`, `introduces_external_effect`,
   `introduces_retry`, `introduces_queue`, `introduces_background_worker`,
   `changes_schema`, `changes_public_api`, `changes_hot_path`,
   `changes_critical_calculation`, and — only when this repo declares
   `owning_domain` — `crosses_domain_boundary`: the new dependency's target
   is a capability outside this repo's own domain. Resolve whether that
   target capability is classed `domain_gateway` in ITS OWN spec if you can
   see it; if you cannot (the target checkout is not in this run), the
   required evidence becomes exactly that resolution, never an assumed pass
   (`domain-boundaries.md`, "What this cannot prove locally"). Each event
   pulls its requirement set into `required_evidence`.

   Three of those events pull more than they did, for one reason: a per-call
   view of a system does not predict its behavior under load.
   - `changes_hot_path` pulls a LOAD evidence requirement, not only a relative
     benchmark — an open-loop measurement against the saturation point recorded
     in `benchmarks/load/baseline.md`. A closed-loop driver backs off when the
     system slows, so it measures the system's own pace and calls it throughput
     (coordinated omission — Gil Tene); a change that moves saturation down
     still passes a relative benchmark that never reached it.
   - `introduces_retry` pulls the `retry_budget` obligation. The budget is
     SYSTEMIC, and that is the whole point: a per-call policy can be
     individually correct — bounded attempts, jittered backoff, a timeout —
     while every caller retrying at once multiplies the offered load, which is
     what sustains a metastable failure after its trigger is gone (Bronson et
     al., "Metastable Failures in Distributed Systems", HotOS 2021). The
     evidence is a budget against the request rate, not a per-call policy
     restated in other words.
   - `introduces_queue` pulls a boundedness declaration: the bound, the
     behavior AT the bound (shed, block, drop-oldest), and what the caller
     observes when it is hit. An unbounded queue does not absorb an overload,
     it converts it into work whose requester has already timed out.

   Vacuous forms, named: a load baseline produced by a closed-loop driver; a
   retry budget declared in the spec and enforced by nothing; a queue whose
   only bound is its channel buffer, with no policy for what happens at it.
6. **Write the change plan.** Decompose into SMALL bounded tasks (one
   concern, ~3 files — the size rule in `references/change-plan.md`), each
   tagged with `ambiguity: none|low|open` and carrying `context:` — the ids of
   only the invariants/constraints/obligations its files touch, which is all
   its dispatch will send. Anything `open` stays with the orchestrator
   tier — never hand an open design question to a cheap implementer. New
   states must each have a filled `recovery` block; new dependencies must have
   the full class checklist.
6b. **Write the acceptance spec — this is where you think hardest.** Fill
   EVERY row of the matrix in `references/acceptance-spec.md` for this
   feature: for each row, ask how a client, a downstream consumer, or an
   operator would observe this feature being wrong, and write a case per
   distinct way — or `na:` with a reason a reviewer could dispute. Be
   unpleasantly thorough on inputs, declared errors, authorization,
   retries and illegal state transitions; those rows are where shipped
   features break. Each case names its `mutation:`. Run
   `references/probes/acceptance-coverage.sh --spec-only <spec>` until it is
   green. Then add to the plan, BEFORE the implementation tasks, one
   `kind: acceptance-author` task per ~8 cases (grouped by matrix row), and
   give every implementation task the `acceptance:` ids it turns green.
7. **Candidate invariants.** If the change implies a new guarantee, propose it
   in `candidate_invariants` with how it could be falsified. It goes to
   ratification via `prod-curate` — write the package into
   `PROD_RATIFY_QUEUE_DIR` (default `.prod/ratify-queue/`), never into the
   blocking lane from here.
8. **Stop at the human moment.** Stop when `tier == 0` **OR when any touched
   capability is `declared: NEW`** — step 2 already calls that "a semantic
   declaration and a human moment", and preamble §7(b) makes semantic
   declarations a fixed point you may not route around. Only the tier
   condition was written here, so a NEW capability on a tier-1 repo passed
   straight through the one gate that exists to catch it. A NEW capability
   additionally needs its CLASS ratified before any obligation can be derived
   from it: a class you inferred is a threshold you invented.
   If `tier == 0`, present the resolved context
   (it fits on one screen — that is the point) and wait for approval before
   any downstream skill runs. Record the approval in the artifact.
   **The acceptance spec is ALWAYS a human moment, at every tier:** present
   its cases (one line each) and matrix, and set `approved_by`/`approved_at`
   only on the human's word. No acceptance-author task is dispatched against
   a `pending` spec.

**An obligation whose mechanism does not exist yet is not a waiver.** When a
derived obligation has no implementation anywhere in the org — no script, no
kit, no platform control — say so in the plan and point at `demos/INDEX.md`:
either the property is already executable there (and the task is to vendor it)
or it is queued (and the task is bounded by that, not by inventing a mechanism
inside a change plan).

**A load or chaos obligation is a PROCEDURE, not a task line.** When the
derived obligations include load evidence (§25) or a chaos scenario (§26, §20),
the plan task points at `references/chaos-load-framework.md` and inherits its
nine steps and its mandatory controls. A plan entry reading "add a load test"
resolves to a closed-loop harness roughly every time, which measures the
harness's politeness and not the service.

## Guardrails

- Preamble rules apply in full; the ones that bite here:
  - You resolve NOTHING by precedent-guessing between policy files (§1).
  - A capability that "seems like it doesn't need reconciliation" still gets
    the obligation; propose a waiver if you disagree (§2).
- Your interpretation is a **hint, not authority**: `prod-review` will
  recompute obligations from the actual diff and fail on divergence. Optimize
  for being auditable, not persuasive.
- Ask, don't guess: if the intent is ambiguous in a way that changes the
  capability mapping or the tier, ask the human ONE precise question rather
  than producing a confident wrong contract. A wrong resolved context is worse
  than no framework — it stamps wrong work with institutional evidence.

## Question

When the intent is ambiguous in a way that changes the capability mapping or
the tier, the deliverable is a QUESTION, not a hedged contract — and preamble
§4 wants it structured like everything else:

```
QUESTION
question: <one sentence, answerable in a word>
candidate_mappings:
  - <capability + class>: <obligations and semantic events this branch pulls>
  - <capability + class>: <same, for the other branch>
blocked: <what does not start until this is answered — normally: everything>
state: <what exists so far — normally: nothing written>
```

Naming what each branch PULLS is the point: it lets the human answer in one
word by seeing the consequence, instead of adjudicating a definition. Emit no
resolved context and no change plan alongside it — a half-filled contract next
to an open question is the confident wrong artifact this step exists to avoid.

## Bail

Use the preamble's BAIL format. Mandatory bails:
- No `production.yaml` in the repo → bail with the minimal spec-lite the repo
  owner must add (`{tier, invariants: [], capabilities: []}`).
- Intent requires a capability class that does not exist in the org vocabulary
  → bail proposing the class, do not improvise one.
