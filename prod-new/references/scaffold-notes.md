# prod-new notes: why the derived-mechanisms rule and the slot rename are what they are

Moved out of `prod-new/SKILL.md` (the host truncates a skill to 20,000 characters after a conversation compacts). The rules stay in SKILL.md; this is the reasoning and the measured incident behind them.

## RULE DERIVED-MECHANISMS, elaborated

**Tracing is the derived mechanism people get wrong in both directions.** A
headless service — a queue consumer, a cron batch, a daemon nothing calls —
owes no inbound trace extraction, and demanding it produces root spans
nothing can parent. But the decline covers ONLY that half: span emission and
EGRESS injection stay warranted, a correlation id is universal, and
continuous profiling is never derived away at all (`mechanism-derivation.md`
§8 and §9). Deleting the observability package because tracing was declined
removes three mechanisms to decline one. The verdict is READ OFF the repo's
own signals, never asked.

**The mechanism is derived; the dimension is not.** Declining the event log
does not decline `bounded_boot` — that question is still owed and still
probed, just answered differently ("boot loads nothing; state lives in
Postgres"). This is the distinction that keeps the rule honest: a CRUD
service should not inherit a journal, a watermark and a compaction loop it
will never run, because a scaffold that ships an event log to a CRUD service
teaches that event logs are the standard. They are not. The standard is
knowing whether you need one.

## Why slots are renamed in paths as well as in contents (Phase 2, step 1)

**Slots live in PATHS as well as in file contents, and `sed` only rewrites
contents.** The template ships a directory literally named `cmd/<SERVICE>`.
Substitute the slot-bearing files and stop there and the scaffold is born
broken: `go build ./...` dies with `malformed import path
"github.com/<owner>/<svc>/cmd/<SERVICE>": invalid char '<'`, which names the
IMPORT rather than the directory and sends the reader looking in `go.mod`.
Measured 2026-08-29 by instantiating the template by hand.


## Phase 3, step 1: minting the load baseline (full text of the tail)

   teaches that red is normal. This includes MINTING the load baseline: the
   template ships `benchmarks/load/` (the generator) plus only
   `baseline-TEMPLATE.md`, and the probe's `load-baseline` row engages the
   moment that directory exists — so run `make load` once against the
   scaffolded service to produce `benchmarks/load/baseline.md` measured on
   the machine that will run it. A capacity number invented at scaffold time
   is the one artifact people quote in a design review; a measured one from
   an empty service is a real lower bound the first feature updates.

## Phase 3, step 4: why the provenance stamp records two hashes

   Without it `scripts/check-template-drift.sh` cannot tell a repo that was
   never scaffolded from one whose stamp was lost, and a vendored gate edited
   later is indistinguishable from one that was always that way. The two-hash
   form is load-bearing: `<OWNER>`/`<SERVICE>` substitution makes the repo's
   copy legitimately differ from the template's, so a single-hash stamp reports
   permanent false drift on every slot-bearing file.

## The load harness is step 3 of a nine-step procedure

**The load harness the template ships is step 3 of a nine-step procedure.**
`benchmarks/load/loadgen.go` is open-loop because
`references/chaos-load-framework.md` says a closed-loop harness cannot measure
past saturation; the sweep, the baseline artifact and the controls that make the
number falsifiable are the rest of that procedure, and a scaffold that ships the
generator without them ships a measurement nobody can refute.

## Phase 1, Q3: the domain classification sub-question (full text)

   **When `_shared/domain-topology.yaml` exists, this question also carries
   the domain classification — never a fifth question, the same batched
   line.** Propose `owning_domain` and `domain_role` from the purpose line
   against the topology's own entries (the human confirms or corrects, same
   as every other proposal here), and for each declared dependency that
   targets another domain, propose which capability it depends on FROM THE
   TOPOLOGY'S OWN METADATA, not from inspecting the target repo — this
   skill's input is one new service and a present human, never another
   repo's checkout. Record the proposed `via:` capability and mark it
   `UNVERIFIED-CROSS-REPO` in the spec rather than a plain pass; confirming it
   is actually classed `domain_gateway` in the target's own spec is
   `prod-review`'s job the first time this dependency's traffic is reviewed,
   never something scaffolded as already checked
   (`references/domain-boundaries.md`, "What this cannot prove locally").
   Where the topology file is absent, skip this paragraph entirely — it is a
   silent N/A, not a gap.

## Phase 3, step 4b: ratifying the SLO objectives (full text)

4b. **Ratify the SLO objectives with the human.** `docs/SLO.md` ships with its
   SLIs measurable and every objective marked `**Proposed objective:**`, and it
   says so in its own first line. That is honest and it is not an SLO: an
   objective nobody agreed to is a wish, and the error budget computed from it
   is arithmetic on a guess. Walk each SLI, get a number, and rewrite the line
   as `**Objective:**` with who ratified it and when.

   `slo-objectives-ratified` FAILS until at least one is ratified, by design and
   for the same reason `load-baseline` does: the number is not the framework's
   to choose. Do NOT satisfy it by editing the marker without the conversation
   -- that converts a wish into a wish with a date on it, and the next person
   reads it as agreed.

   An SLI whose objective genuinely cannot be set yet (no metric for it) stays

## How a reviewer tells whether Phase 2 was followed

**How a reviewer tells whether this was followed.** Three checks, none of
which requires re-deriving anything: every `out_of_scope` entry names a
property rather than a preference; no absent mechanism is still named in
`coverage-floors.txt` or the `Makefile` guards; and the probe's report shows
NA where the spec declines rather than a shorter report with rows missing.


## Phase 3, step 3: why a gate script must be run (full text)

3. **RUN every gate script you authored, then break what it guards and watch
   it go red.** Phase 2 ships a whole `scripts/` directory, and a shell gate
   is the easiest thing in this repo to ship broken: `bash -n` parses it and
   executes nothing, so a script that dies on its first line still "passes
   validation" and then prints a confident wrong verdict. Execute it, read
   its output, and confirm it FAILS when it should — including when its input
   set is empty (see preamble §4b). An unrun gate is an ungated dimension.

## Phase 2, step 1: the rename check (full text)

   Rename the path too, then check with `find . -name '*<*>*'` returning
   nothing. A content grep is not that check: it reported zero remaining slots
   while the directory was still sitting there, which is how this was missed the
   first time.

## Phase 2, step 2: which debris items bite

   Items 7 and 8 of that list are the ones that bite: a stale line in
   `scripts/coverage-floors.txt` fails the ratchet as if coverage had
   regressed, and the `Makefile`'s `Fuzz*` and e2e name-guards fail loudly
   for a target that is deliberately gone.

## Phase 3, step 6: report the not-warranted verdicts

   Report the not-warranted verdicts as prominently as the warranted ones. A
   reader who finds no outbox six months from now will otherwise assume it was
   forgotten, and either add one nothing needs or distrust the whole scaffold.


## Phase 3, step 1: why no load baseline ships

   `load-baseline` until `make load` mints a measurement ON THIS HARDWARE (no
   baseline ships in the template, because a number measured on somebody else's
   laptop is the one artifact people quote in design reviews without ever having
   measured it), 

## Moved out of SKILL.md (prod-new, FLX headroom p303): rationale and examples, verbatim

The thesis this skill exists to serve: **retrofitting the standard costs weeks; being born with it costs an afternoon.** Everything the brownfield path has to negotiate — a core that already does I/O, a test suite with no provenance, a CI that runs one lane, a manifest nobody checks — is free if it is there from the first commit. So this skill installs the whole machine, not a starting point to grow into it.

Elaboration (tracing is derived in both directions: a headless service owes no inbound extraction, but span emission, egress injection and a correlation id stay; and the mechanism is derived while the DIMENSION is not, so declining the event log does not decline `bounded_boot`): `references/scaffold-notes.md`, read when you record a decline for any of them.

Each gets a class (`external_effect`, `source_of_truth`, `event_consumer`, `event_producer`, `external_read`, `connection`, `signer`, `domain_gateway`) — and the class carries its obligations and scenario checklist automatically.

If several services in a row overturn the same verdict, the property that produced it is wrong — fix it in the reference, not with a special case here.

Phase 2 then scaffolds the derived set, not the full one.

Both kinds start from a full, working tree, so later removal is checkable and nothing is assembled from parts.

The derivation reference's "What removal actually costs" table says which of three shapes each mechanism has — **package + wiring**, **wiring only**, or **declaration only** — and the nine-item debris list says what a package-shaped removal leaves behind.

A scaffold that ships red teaches that red is normal.

`bash -n` executes nothing, so a script that dies on its first line still "passes".

The two-hash form is load-bearing because `<OWNER>`/`<SERVICE>` substitution makes the repo copy differ legitimately from the template (`references/scaffold-notes.md`).

This is not hypothetical: it broke the first bootstrap run after read-only landed.
