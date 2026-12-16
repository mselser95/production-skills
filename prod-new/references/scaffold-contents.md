# What the scaffold ships, mechanism by mechanism (prod-new Phase 2)

Moved out of `prod-new/SKILL.md` so that file stays under the 20,000-character limit Claude Code truncates a skill to after a conversation compacts. The rules of Phase 2 (the ordered steps, the stop condition, the two homes for an invariant) stay in SKILL.md; this is the catalogue behind them, with the reasoning.

What ships, for the mechanisms that survive derivation:

**Zones** — `internal/domain` (pure: no I/O, no clock, no random, no
goroutines), `internal/app` (orchestration over ports; state transitions with
their recovery semantics), `internal/adapter/{in,out}` + `internal/platform`
(shell), `cmd/<service>` (composition root only).

**Determinism** — clock, randomness and ID generation are injected ports with
real implementations at the composition root and deterministic fakes in tests;
`Output = F(code, config, state, inputs)` with all four versioned and surfaced
(build revision + config digest in a `build_info` metric, the health body, and
as base attributes on every span).

**Event sourcing / replay** — with `Apply(state, event) -> (state, effects)`
in the core; and, ALWAYS, the `regressions/` replay corpus harness that drives
fixtures through the real decode→core→serve path asserting invariants at every
transition.

Do not assume the event LOG applies, and do not treat it as a yes/no — §1 of
`references/mechanism-derivation.md` returns a ROLE: `produce`, `consume`,
`both`, or `none`. Durable state is not the test (a CRUD service has durable
state and wants no event log), and neither is "event sourced" on its own: the
role decides which machinery ships. A consumer gets a cursor and a gap guard
and NO optimistic concurrency, because it never assigns a sequence and so has
nothing to conflict with; a producer gets the version check and no gap guard,
because it cannot receive a hole in a sequence it assigns itself. Scaffolding
one role's machinery for the other yields a guard that can never fire, which
is the hardest kind of dead code to notice.

`both` is the ordinary case, not an exotic one — this template's own
downstream service ingests an upstream feed and originates trades. When the
role is `both`, §1's one-log-or-two question goes into the Phase-1 batched
message and its answer into the spec. When it does not apply, that is a RATIFIED DECLINE with its
deriving property in the spec's `out_of_scope`, never a silence.

The mechanisms that travel WITH the log are derived from it and recorded the
same way: snapshots + compaction (§4) exist to bound a replay, so no log means
nothing to snapshot; and the outbox's durability STRATEGY (§3) changes shape
entirely — with a log the outbox can be a projection plus a delivery watermark,
without one the outbox record is the only evidence the intent ever existed and
must be atomic with the state change it accompanies.

**The corpus is not derived — only the log is.** `regressions/` stays required
either way: it is fixtures driven through the real path asserting invariants,
which is valuable whether or not those fixtures came from a durable log. A
repo that declines event sourcing still owes its regression corpus, and the
probe must not let one excuse the other.

**Effects** — the outbox, WHEN derived (§3: warranted only if this service
causes effects outside itself that must not be lost; a service whose every
capability is `source_of_truth` or `external_read` writes nowhere a crash could
lose it, and "we write to our own database" is not an external effect). Where
it applies: intent is journaled before any external effect, and the recovery
function is table-driven over the full "journal says X, world says Y" matrix.
The idempotency key is minted per ENTRY and persisted with it — not per
`Publish` invocation, or every recovery pass presents a fresh key and defeats
the deduplication the key exists for.

**Observability** — a tracing port with a no-op default plus a structured-log
adapter (no library dependency), spans on every declared critical transition,
a metrics manifest, a spans manifest, and the contract test that scrapes the
real endpoint and fails on drift in BOTH directions. One counter per ratified
invariant, each asserted to stay 0 and asserted to increment under a
deliberately violating call so it is never dead code.

**Four signals, not three.** Profiles are the fourth, and they are the one the
scaffold ships only half of: `pprofhttp` plus `benchmarks/profile.sh` is the
ON-DEMAND half — someone taking a profile while the incident is still live.
`dimensions.md` §8 requires the CONTINUOUS half too, in every service headless
or not, because the profile that explains a regression is the one that was
already being taken when it happened. That half lives in the deployment (an
always-on sampling profiler shipping to a store with retention), so the
scaffold cannot ship it and must not imply it did: say what the template gives
(on-demand) and what the service owner still owes (continuous collection, with
the build identity attached so profiles are comparable across a deploy). The
inbound half of tracing, by contrast, is derived — see RULE
DERIVED-MECHANISMS.

**Where a new mechanism comes from.** Everything this template vendors was
de-risked as a runnable demo first — see `demos/INDEX.md`, whose worked example
is `scripts/kill-durability.sh`. When you find yourself scaffolding a mechanism
this repo has never proven end to end, that is a demo to write before it is a
file to ship: a scaffold that installs an unproven mechanism teaches that the
mechanism is standard when nobody has watched it work.

**Verification** — `verification/ratified/` (seed invariants as executable
tests, each with its non-vacuity mutation recorded), `verification/conformance/`
(a kit per declared capability class, wired to every adapter),
property/metamorphic tests over the core, a fuzz target per decode boundary
with a seed corpus, and the `.prod/ratify-queue/` packages behind each
invariant.

**Two homes for an invariant, and they are not interchangeable.** The probe
treats every file in `.prod/ratify-queue/` as backing a RATIFIED invariant: it
applies that package's `non_vacuity_check` and runs `expect_red` SCOPED TO
`verification/ratified/`. So a package whose evidence is a property test in
`internal/domain` cannot live there — the scoped run finds no such test,
prints `ok [no tests to run]`, and the probe classifies that as
STAYED-GREEN, i.e. a vacuous invariant, i.e. a FAIL. Therefore:

- **Ratified** ⇒ an executable test in `verification/ratified/`, a package in
  `.prod/ratify-queue/` carrying a real `non_vacuity_check` (file /
  expect_red / find / replace), and an entry under `invariants:` in
  `production.yaml`. The mutation must make the TEST fail, not the BUILD —
  the probe reads a compile break as a decayed mutation, not a detection. It
  also passes on the UNMUTATED scaffold: literal distinct fixture ids (no
  computed keys), a fresh store per case, each test traced once before emit.
- **Candidate** ⇒ an entry under `invariants_pending_ratification:` in `production.yaml` (the
  probe already reads that key and reports its count separately), with its evidence package
  anywhere that is NOT the ratify-queue — `.prod/candidates/` with a README explaining the split
  works well. Exercise it continuously as a property; it gates nothing until a human ratifies
  it, at which point the test moves into the trusted set and the package moves into the queue.

Writing a candidate into the ratify-queue to "keep them together" turns a green
probe red for a reason nobody will diagnose. Writing an unratified test into
`verification/ratified/` is worse: it launders scaffold-time authorship into
ratification, which the human gate exists to prevent.

**If the harness write-masks `verification/ratified/`, that is expected.** The
preamble puts the trusted set out of reach of every prod-* skill, and this
skill is the exception that CREATES it — a greenfield repo has no invariants
until Phase 2 writes them. If a write is refused there, do not route around it
silently: say plainly which file you are creating and why this skill is
allowed to, or bail. Creating the seed invariants is in-contract; editing an
existing repo's ratified set never is.

**Gates and lanes** — `make check-fast` (seconds), `make verify` (the full
lane), `make test-advisory` (candidate build tag), `make bench`,
`make verify-standard` (the standard's own probe), `make check-registries`
(expiry gates the build); CI wires them as staged jobs with a nightly trend
lane for mutation, extended fuzz and soak. Coverage carries a per-package
ratchet plus changed-line coverage as a signal.

**Governance** — `production.yaml` (semantics only, `verified:`/`assumed:`
split per capability, ratified declines, no invented escape keys — plus
`service.owning_domain`/`service.domain_role`/`domain_dependencies` ONLY when
Phase 1's Q3 carried the domain sub-question), `AGENTS.md` from `references/agents-template.md`
(its `<IF DOMAIN-AWARE>` lines instantiated under the same condition; the service's own rules are added to it,
never substituted: the spec pointer to `production.yaml` and the gate commands stay), `CODEOWNERS` (at the repo
root, as in the template; never omitted: the owner the request names, else the requester's or team's handle,
else a concrete provisional handle plus a "confirm the owner" open question; no `@<OWNER>` slot survives),
`registries/{flags,waivers,quarantine,contract-debt}.yaml` plus
`registries/domain-boundaries.yaml` when domain-aware, `docs/RUNBOOK.md`,
`docs/SLO.md` (objectives marked proposed), `observability/alerts.md`, and the
`.prod/evidence/` record the probe writes per commit.
