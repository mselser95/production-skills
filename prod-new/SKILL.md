---
name: prod-new
description: >
  Greenfield: scaffolds a NEW service repo born at the standard (core/orchestration/shell zones, tracing, metrics,
  registries, every gate wired in CI and Makefile), deriving only the machinery needed. Use when no repo or code
  exists yet ("create a new service", "start a repo for X"); existing repo: prod-bootstrap. Storage or topology
  undecided: prod-architect first.
---
## When to use

- What it is: Greenfield: creates a new service repo born at the standard instead of retrofitted to it, so the easiest code to write in the repo is already the compliant code.
- Use when: a new service or repo is being created ("new service", "start a repo for X", "scaffold a greenfield service", "scaffold a new Go service at the standard", "armemos el repo nuevo de X").
- Do not use when: the repo already exists — that is prod-bootstrap (brownfield onboarding, which inventories and ratchets instead of scaffolding); or the ask is a task inside an existing governed repo (prod-spec).

# prod-new — a repo born at the standard

Read `references/preamble.md` first, then `references/tier-policy.yaml` (every
threshold and class checklist), `references/dimensions.md` (the completeness
list), `references/mechanism-derivation.md` (which machinery this service
actually needs) and `references/verification-probes.md` (verify the effect,
never the report). If `_shared/domain-topology.yaml` exists, also read
`references/domain-boundaries.md` before Phase 1 — it decides whether Q3
carries a domain sub-question at all.

The thesis this skill exists to serve: **retrofitting the standard costs
weeks; being born with it costs an afternoon.** Everything the brownfield path
has to negotiate — a core that already does I/O, a test suite with no
provenance, a CI that runs one lane, a manifest nobody checks — is free if it
is there from the first commit. So this skill installs the whole machine, not
a starting point to grow into it.

## Contract

- **Input:** a service name, a one-line purpose, and a present human for four
  questions. Optionally: the git owner/org and a language (default Go).
- **Output:** a repo whose FIRST commit already satisfies the standard —
  `make verify-standard` green, `make verify` green, every dimension either
  implemented or a ratified decline with its reason. Plus the PR/branch that
  proposes it, if the remote already exists.

## Decision rules

- **RULE DERIVE-FIRST:** every threshold, obligation, scenario checklist and
  gate comes from `tier-policy.yaml`. If you are about to ask for a number,
  the policy already answered it.
- **RULE FOUR-QUESTIONS:** the human is asked exactly four things, in ONE
  batched message with your proposal pre-filled for each (see Phase 1). Never
  an interrogation, never a question whose answer you can derive.
- **RULE BORN-COMPLETE:** the scaffold ships metrics, continuous profiling,
  the observability contract, invariant counters, conformance kits, the replay
  corpus, registries + expiry gate, and all lanes wired — plus tracing wherever
  RULE DERIVED-MECHANISMS says it is warranted. A dimension the service
  genuinely cannot have yet is a **ratified decline recorded in the spec**,
  never an omission.
- **RULE DERIVED-MECHANISMS:** the ARCHITECTURAL machinery — event log,
  inbox/dedup, outbox, snapshots, reconciliation, and the INBOUND half of
  distributed tracing — is not shipped unconditionally. It is DERIVED from the
  Phase-1 answers per `references/mechanism-derivation.md`, and a mechanism
  derived NOT WARRANTED is left out with its deriving property recorded in
  `out_of_scope`.

  Elaboration (tracing is derived in both directions: a headless service owes no
  inbound extraction, but span emission, egress injection and a correlation id
  stay; and the mechanism is derived while the DIMENSION is not, so declining the
  event log does not decline `bounded_boot`): `references/scaffold-notes.md`,
  read when you record a decline for any of them.
- **RULE EMPTY-BUT-REAL:** the scaffold's example capability, invariant,
  fixture, kit and span are REAL and exercised by the gates, not TODOs. A
  scaffold whose tests pass because they assert nothing teaches the opposite
  of the standard.
- **RULE STACK-DEFAULTS:** durable relational state is PostgreSQL (`migrations/*.sql`,
  a `docker-compose.yml` db service, `DATABASE_URL` from env) and a UI, when one is
  asked, is a React + Vitest app under `web/` whose test script CI runs as a
blocking step (`npm --prefix web run test`). "No storage
  preference", "keep it simple", an offline gate or a derived CRUD verdict never
  switch these: no file/SQLite/embedded store, no server-rendered HTML page.
  Offline means a storage port with a fake for tests plus a Postgres adapter
  behind it, not a different database.
  Secrets stay out of the tree: tests build credentials at runtime, never as
  string literals that look like secrets; `.env.example` lists keys with empty
  values or `${VAR}` references; compose files interpolate `${VAR:?msg}`.
- **RULE NO-INVENTED-SEMANTICS:** capability semantics, invariants and the
  tier come from the human's answers. You may propose them from the purpose
  line; you may not decide them.

## Phase 0 — design input (only when prod-architect handed one over)

Open design gap: this skill does NOT run `assemble.py` today (Phase 2 scaffolds by its own steps), so a selection
cannot replace any argv. What IS consumed, and nothing more:
1. Validate with `python3 -I -B <production-skills>/scripts/selection-to-assemble.py --selection <file> --dest <dir> --cards-dir <production-skills>/prod-architect/cards`; exit 2 (refused) goes back to the human, never worked around; exit 3 (internal error) is a tool bug: stop and report. The printed argv is not run.
2. The selected modules, `layout` and slot values are the scaffold's REQUIRED PIECES: list them in Phase 1's proposal. They are the pieces the scaffold must contain; Phase 2 does not yet run the assembler (tracked).
3. Do not re-ask what the ADR answers: Q1 (what it does and owns) and Q3 (boundaries) come from its context and decisions, confirmed in one line. Q2 (tier) and Q4 (never-events) stay yours unless the ADR states them.
4. WHAT vs HOW: the ADR wins on WHAT (modules, layout, slots; a queue or broker module is WHAT). The outbox / event-log mechanism Phase 1b derives is HOW and is kept unless the ADR explicitly rejects it; then STOP.
5. If any prod-new rule contradicts the ADR, STOP and return the contradiction to the human. Never silently override either.

## Phase 1 — The four questions (one message, proposals pre-filled)

Everything else is derived. Ask:

1. **What does it do, and what does it own?** (one line each) — this is the
   only genuinely free-form input; it drives your proposals for the rest.
2. **Tier**, proposed from consequence: irreversible external effects +
   unreconstructable data integrity ⇒ T0; feeds a T0 consumer ⇒ T1 with the
   T0 invariant-flake rule; internal tooling ⇒ T2.
   The human may pick LOWER than your proposal. That answer is ratified and
   you do not argue it — but do not quietly shrink the build to match either.
   The tier sets the THRESHOLDS (coverage signal, which lanes gate, whether a
   flaky invariant may be quarantined); it does not cap what you implement.
   Ship the full machine, and record the over-delivery in `production.yaml`
   as a deliberate fact, so the next reader sees a T2 repo that runs fuzz and
   benchmarks on purpose rather than a repo whose tier looks mislabelled.
3. **Boundaries**, proposed as a capability list with classes from the purpose
   line: which external systems it calls, is called by, reads, consumes, or
   holds state in. Each gets a class (`external_effect`, `source_of_truth`,
   `event_consumer`, `event_producer`, `external_read`, `connection`,
   `signer`, `domain_gateway`) — and the class carries its obligations and
   scenario checklist automatically.

   **When `_shared/domain-topology.yaml` exists, Q3 also carries the domain classification**
   (same batched line, never a fifth question): propose `owning_domain` and `domain_role` from the purpose
   line against the topology, and each cross-domain dependency's `via:` capability FROM THE TOPOLOGY'S
   METADATA, never from another repo's checkout, marked `UNVERIFIED-CROSS-REPO` in the spec (`prod-review`
   confirms the gateway later). Topology file absent: skip silently, a N/A not a gap. Full text:
   `references/scaffold-notes.md`.
4. **What must never happen?** — seeded with candidates you infer from the
   purpose (conservation, at-most-once effect, no stale-as-fresh, authz
   boundaries). These become the seed invariants; they are the reason the repo
   has a `verification/ratified/` at all.
   The human ratifies a SUBSET. What they did not ratify is not discarded and
   not silently promoted: it is a CANDIDATE, and candidates have their own
   home (see "Two homes for an invariant" under Phase 2).

Two things you DERIVE and merely state (never ask): whether durable
orchestration is needed (a multi-step saga with external effects ⇒ yes; a
stateless transform ⇒ no) and the latency budget's implication (a sub-ms hot
path keeps the shell's own recovery protocol rather than routing through a
durable engine).

## Phase 1b — Derive the mechanism set (no new questions)

Run `references/mechanism-derivation.md` against the four answers. It takes the
purpose line, what the service OWNS, and the declared capability classes, and
returns per mechanism `warranted` / `not warranted` / `needs one more
question` — **each naming the property that decided it.**

This is machinery for deriving MORE from the same four answers, never a fifth
question. The single verdict that may reach the human is `needs one more
question`, and it rides inside the Phase-1 batched message rather than
becoming another round trip.

Present the verdicts WITH their properties. A verdict is a proposal: the human
may overturn any of them, and an override is recorded with THEIR reason, not
yours. If several services in a row overturn the same verdict, the property
that produced it is wrong — fix it in the reference, not with a special case
here.

Phase 2 then scaffolds the derived set, not the full one.

## Phase 2 — Scaffold (the derived machine)

Run the derivation FIRST (`references/mechanism-derivation.md`), then scaffold
the set it returns. The four Phase-1 answers are its whole input; it is not a
fifth question.

Template-body builds dispatched to an agent follow the routing in
`references/dispatch.md`. Dispatch messages follow `references/dispatch-message.md`.

**How a partial scaffold is produced, in order.** Two agents following this
must land on the same tree, so the order is fixed and each step is checkable:

1. Select the example, then instantiate every `<slot>`. The event-log
   derivation's verdict picks it: role `none` (state is arbitrary writes, not a
   fold) selects `crud`; any other role selects `events`. Run
   `scripts/select-example.sh <events|crud> <dest>` from the installed skill
   directory (the one holding `template/` and `template-crud/`). `<dest>` must
   be new or empty; `crud` needs network once, to pin pgx. Both kinds start
   from a full, working tree, so later removal is checkable and nothing is
   assembled from parts. The script does not fill slots.

   **Slots live in PATHS as well as in file contents, and `sed` only rewrites
   contents** (`cmd/<SERVICE>` is a directory): why and the measured failure are
   in `references/scaffold-notes.md`.

   Rename the path too; `find . -name '*<*>*'` must return nothing (a content grep is not that check).
2. For each mechanism the derivation returned `not warranted`, apply its
   removal shape — and for the event log, note that the ROLE decides what
   comes out even when the log itself stays. The event log and its example
   are not trimmed by hand: the unselected example's removal set lives in
   `select-example.sh`. The derivation reference's "What removal actually costs"
   table says which of three shapes each mechanism has —
   **package + wiring**, **wiring only**, or **declaration only** — and the
   nine-item debris list says what a package-shaped removal leaves behind.
   Items 7 and 8 bite (stale `coverage-floors.txt` line; `Fuzz*`/e2e `Makefile` guards): see `references/scaffold-notes.md`.
3. Record every verdict in `production.yaml` — warranted ones as capability
   entries, not-warranted ones under `out_of_scope` with the DERIVING
   PROPERTY as the reason: a full sentence, as the template's are, naming it
   AND when the decline lapses, never a bare "not needed". `out_of_scope` is a
   LIST: one `- <id>: >` entry per declined mechanism, never a mapping.
4. Run `make verify-standard`. A correctly trimmed scaffold reaches FAIL 0
   through NA rows, because the probe reads those declines. If a row FAILs
   instead of going NA, the decline is missing or misspelled — fix the spec,
   never the probe.

**How a reviewer tells whether this was followed:** every `out_of_scope` entry names a property, no absent mechanism is still named in `coverage-floors.txt` or the `Makefile` guards, and the probe shows NA (not missing rows) where the spec declines.

**Stop only for an unsupported language or store.** The templates are Go over
Postgres. A request in another language (Rust, say) or on a store neither
example speaks is not scaffolded by improvisation: say so and stop with
`blocked_on: language-unsupported`. A non-event-sourced service is NOT a stop:
it selects `crud` in step 1. `template-crud/README.md` lists what that
example still owes; carry those items into the spec as open, never as done.

What ships for the mechanisms that survive derivation (zones, determinism,
event sourcing and the corpus, effects, observability and profiles, verification,
gates and lanes, governance): read `references/scaffold-contents.md` when you
select the files of the scaffold, before Step 2 removes anything. Two rules from
it bind even if you do not:

- **Two homes for an invariant.** Ratified means an executable test in
  `verification/ratified/`, a `.prod/ratify-queue/` package with a real
  `non_vacuity_check` (the mutation must make the TEST fail, not the BUILD) and
  an `invariants:` entry. A candidate goes under `invariants_pending_ratification:`
  with its evidence OUTSIDE the ratify-queue (`.prod/candidates/`). Never write a
  candidate into the queue, and never an unratified test into `verification/ratified/`.
- **A write-mask on `verification/ratified/` is expected here.** This skill
  creates the seed invariants; if a write is refused, say which file and why, or
  bail. Editing an existing repo's ratified set is never in-contract.

## Phase 3 — Prove it, then hand it over

Check the scaffold against `references/acceptance.md` (27 mechanism rows, 10 traps).

1. Run `make verify` and `make verify-standard`, at most `PROD_MAX_ITERATIONS`
   (default 5) fix-and-rerun rounds; a FAIL after the last → STOP, escalate
   to the human with state (probe table, branch). **The standard's own probe
   must report zero FAIL on the empty service** — the SERVICE, after this phase
   completes, not the template directory it was copied from. Two rows are
   legitimately red until this phase does its work, and knowing which is the
   difference between finishing the scaffold and softening the probe:
   `load-baseline` until `make load` mints a measurement ON THIS HARDWARE (none ships in the template), and `provenance-headers` until the first commit exists. A scaffold that ships red
   teaches that red is normal. MINT the load baseline: run `make load` once against the scaffolded service so `benchmarks/load/baseline.md` is measured on
   the machine that will run it. Never invent a capacity number (`references/scaffold-notes.md`).
2. Verify non-vacuity of what you shipped: each seed invariant observed RED
   under its recorded mutation, each fuzz target executed, the replay fixture
   red on a deliberately broken variant. Record the evidence where the
   artifact lives.
3. **RUN every gate script you authored, then break what it guards and watch
   it go red**, including with an empty input set (preamble §4b): `bash -n`
   executes nothing, so a script that dies on its first line still "passes".
   An unrun gate is an ungated dimension (`references/scaffold-notes.md`).
4. **Stamp the scaffold provenance**: run `scripts/stamp-template-provenance.sh`
   so `.prod/template-provenance.yaml` records every vendored file with BOTH
   hashes — this repo's instantiated copy and the template file it came from.
   Without the stamp `scripts/check-template-drift.sh` cannot tell a repo never scaffolded from one whose stamp was lost. The two-hash
   form is load-bearing because `<OWNER>`/`<SERVICE>` substitution makes the repo copy differ legitimately from the template (`references/scaffold-notes.md`).
4b. **Ratify the SLO objectives with the human.** `docs/SLO.md` ships every objective as
   `**Proposed objective:**`. Walk each SLI, get a number, rewrite the line as `**Objective:**` with who
   ratified it and when. `slo-objectives-ratified` FAILS until one is, by design: the number is not the
   framework's to choose. Do NOT edit the marker without the conversation. An SLI with no metric yet stays
   Proposed and is reported as pending, not hidden (`references/scaffold-notes.md`).

5. Emit the first `.prod/evidence/<sha>.json`. Delete any evidence record the
   template shipped: a record naming another commit, produced by an older
   probe with different row names, is a green attestation for a state this
   repo was never in.
6. Report: the four answers as ratified, **the mechanism derivation — every
   verdict with the property that produced it, including the NOT-WARRANTED
   ones** — what was declined and why, what was ratified vs left CANDIDATE, the
   probe table, and the ONE command the next engineer runs to add their first
   feature (`prod-spec`). Where domain-aware: `owning_domain`/`domain_role`
   as ratified, and every `domain_dependencies` entry with the gateway it
   resolves through (or the UNVERIFIED-CROSS-REPO flag if it couldn't be
   confirmed). Nothing else should be left for the human to remember.
   Report the not-warranted verdicts as prominently as the warranted ones.

**The load harness the template ships is step 3 of a nine-step procedure** (`references/chaos-load-framework.md`;
open-loop on purpose): the sweep, the baseline artifact and the falsifiability controls are the rest; see `references/scaffold-notes.md`.

## Guardrails

- Preamble in full. Greenfield-specific:
  - **Never ship a TODO where a mechanism belongs.** An empty registry is
    fine (it has no entries yet); an empty *checker* is not.
  - **Never ship a passing test that asserts nothing** — that is the
    coverage theater the standard exists to prevent, installed as a habit.
  - The scaffold's own `verification/**` is trusted-set: the repo is created
    with CODEOWNERS and deny-rule guidance covering it from commit one.
  - If the human is absent, BAIL: tier, boundaries and invariants are
    semantic and are never guessed.

## Bail

Preamble format. Expected `blocked_on`: `headless` (no human for the four
questions), `repo-exists` (use prod-bootstrap), `language-unsupported` (the
template is Go today — say so rather than improvising a half-scaffold).

**`chmod u+w` everything copied out of the installed skill directory.** The
installed TCB is left read-only by `install.sh` (so an incidental write to a
trusted file fails loudly instead of silently), and `cp` preserves mode — so a
template copied into the target repo arrives read-only and the first edit that
fills its slots dies with EACCES. Copy, make writable, then fill. This is not
hypothetical: it broke the first bootstrap run after read-only landed.
