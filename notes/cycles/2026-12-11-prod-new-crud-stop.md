# prod-new: CRUD verdict stops the scaffold (NEEDS OWNER)

Finding (live A/B, Codex, 7 DEV tasks, old and new text both 1/7): in 5 of 7 tasks the agent wrote
zero files and stopped, citing the skill, because the derived verdict was CRUD and the template is
event-sourced.

## Where the stop comes from
- `prod-new/SKILL.md:230` "When the derivation and the template disagree, say so and stop": the
  example domain is a fold, app journals before applying, so a non-event-sourced service "cannot be
  scaffolded by omission today ... a broken event-sourced skeleton, not a CRUD one".
- `prod-new/references/mechanism-derivation.md:609-645` ("The blocker: the example is monolithically
  event-sourced"): domain is `Apply(state, event)`, app's constructor requires the journal port,
  `internal/domain/replay_corpus_test.go` drives fixtures through the fold. Verdict: "the scaffold
  cannot yet honour them. Say so to the human rather than shipping a broken tree".
- SKILL.md:72-79 and step 2 (~205) ("apply its removal shape") are rationale and removal shapes for
  wiring-only / declaration-only mechanisms; they do not override :230 for the event log.

## Intended behaviour
Documented as out of scope today: the skill and the derivation reference both say a CRUD scaffold
cannot be produced from this template. The agents followed the text correctly. Stripping the log
from SKILL.md alone would tell agents to amputate the fold across domain, app, the replay-corpus
test and the composition root, which the reference calls out as yielding a broken tree. So the
contradiction is real and a skill-only edit is not honest.

## Proposal (template change, owner-gated)
Add a second example domain to `prod-new/template/` that is not a fold: same zones and gates,
arbitrary writes through a repository port (Postgres adapter plus fake) instead of `Apply` plus a
journal; its own replay-corpus harness driven through the real write path (the corpus is owed
either way, mechanism-derivation.md:606). Make the scaffold SELECT the example from the
event-log verdict (events vs CRUD) instead of amputating one. Then SKILL.md:230 shrinks to "stop
only for unsupported language or store", and the "files that go with the event log" list
(platform/eventlog, adapter/out/store journal, domain fold + its replay test, coverage-floors
lines, Makefile Fuzz/e2e guards) becomes the unselected example's removal.
Until then CRUD tasks in DEV measure the template gap, not agent behaviour.

## Graders
CRUD tasks (e.g. invoices-staff-ui) run zones/postgres/react_ui/governance checks via newcheck.py,
so a zero-file stop FAILs. `rust-language-stop` expects a stop (Go-only template) and is unchanged.
