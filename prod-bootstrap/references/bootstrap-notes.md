# prod-bootstrap notes: pricing a removal, and the non-Go measurement

Moved out of `prod-bootstrap/SKILL.md` (the host truncates a skill to 20,000 characters after a conversation compacts). The rules stay in SKILL.md.

## Phase 1b: if a removal proposal is accepted (full text)

**If a removal proposal is ever accepted, price it honestly.** The derivation
reference's "What removal actually costs" section classifies each mechanism as
**package + wiring**, **wiring only**, or **declaration only**, and lists the
nine kinds of debris a package-shaped removal leaves — including the two that
fail LATER and blame something else: a stale line in the coverage floors reads
as a coverage regression, and a `Makefile` name-guard fails loudly for a fuzz
or e2e target that is deliberately gone. A removal task that stops at deleting
the directory produces a red repo whose redness points somewhere useless.

**Brownfield is where package-shaped removal is actually executable**, and it
is worth knowing why. `prod-new` cannot yet scaffold a non-event-sourced
service by omission, because the template's own example IS a fold across three
layers. Here there is no template example — the repo's domain is whatever it
already is — so the mechanism really is separable from it. That asymmetry is
recorded in the derivation reference; do not carry `prod-new`'s blocker over
to a repo it does not apply to.


## Toolchain support: what the refusal measured

It now REFUSES to run on anything else (`PROD_LANG` detection, exit 2) rather
than emitting rows that measure its own blind spot. Measured against a C++/CMake
repo with the guard disabled: `PASS 3  FAIL 52  NA 2`. Fifty-two rows saying
nothing about the code, and the one real finding among them unfindable.


## Phase 1b: tracing derivation on brownfield (full text)

  **Brownfield is where §8's tracing derivation is at its strongest**, because
  its inputs are repo signals — listeners, registered routes, declared ports,
  the shape of the work loop — and here they are all present to read. Derive
  the verdict; put it to the human only if the signals contradict each other
  (the usual case being a consumer that also exposes an admin endpoint);

## Phase 3: why chmod u+w (full text)

**`chmod u+w` anything copied out of the installed skill directory.** The
installed TCB is read-only (install.sh leaves it that way so an incidental write
fails loudly instead of silently), and `cp` preserves mode — so a template
copied into the target repo arrives read-only and the very next edit to fill its
slots fails with EACCES. Copy, then make writable, then fill.


## Phase 4: a never-run mechanism is a demo first (full text)

**A gap whose mechanism this org has never run is a demo before it is a plan
task.** `demos/INDEX.md` lists the properties already made executable and the
vehicle each travels by ([A] per repo, [B] once per org). A [B] row is not a
repo task at all — the repo only owes participation in a control installed
elsewhere, and writing it as a per-repo task produces a plan the team cannot
execute.


## Toolchain support: adding a toolchain (full text)

Adding a toolchain means giving it the equivalent of every language-bound row —
build, unit tests, race (TSan for C++), coverage plus the per-package ratchet,
lint (clang-tidy), fuzz (libFuzzer), benchmarks (google-benchmark) — and wiring
them in. A row with no equivalent becomes an explicit, ratified N/A with a
reason. Never a silent skip: that is the one change that would make the probe
worse than absent.


## Phase 5: load and chaos gaps (full text)

**A load or chaos gap is closed by the procedure, never by a script somebody
improvises.** `references/chaos-load-framework.md` is what a §25 or §26 plan
task executes: the steady state declared first, the detector calibrated before
the subject, and the controls that make the result falsifiable. Its step 5 is
the one that saves the most time here — the faults are DERIVED from the
capability class's scenario checklist, so nobody has to invent a fault list.


## Phase 6: what gets built (full text)

What is missing gets BUILT — the scenario tests for every untested
checklist entry, the fuzz targets on every decode boundary, the mutation
baseline, the missing security gates, the benchmark baseline and its versioned
workload, the tracing/observability wiring, the integration lane, the
compatibility check, the runbooks.


## Phase 2, item 4: quoting the property (full text)

Where a decline comes
   from Phase 1b's derivation, quote the PROPERTY that produced it rather than
   restating the conclusion: "no outbox — every declared capability is
   source_of_truth or external_read, so nothing leaves this process that a
   crash could lose" is a decline a future reader can check against the
   capability list. "No outbox — N/A" is one they can only trust.

## Moved out of SKILL.md (prod-bootstrap, p303): rationale and measurements, verbatim

Both lists carry the property that decided them, so a reader can disagree with the reasoning rather than just the conclusion.

Deleting working machinery is a bigger decision than adding some, the repo may know something the derivation does not, and preamble §3 keeps you out of existing code regardless.

Invariants are the one item with no sound default: "what must never happen" cannot be inferred from an inventory, and a seed list accepted by silence puts the framework's most load-bearing artifact into the spec on the strength of nobody objecting.

A gap identified and left as a plan item is a bootstrap that did half its job.

About sixty of its lines are `go build ./...`, `go test`, `--include='*.go'`, `//go:build` tags, golangci-lint and Go coverage profiles.

Measured against a C++/CMake repo with the guard disabled: `PASS 3 FAIL 52 NA 2`. Fifty-two rows saying nothing about the code, and the one real finding among them unfindable.
