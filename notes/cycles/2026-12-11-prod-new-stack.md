# Cycle 2026-12-11: prod-new picks the wrong stack (H2)

## Hypothesis
prod-new has no stack rule. A compliant agent that reads it is never told "Postgres for relational
state, React when a UI is asked", so under pressure from the task wording it picks the cheapest thing.

## Evidence
Live Codex cell `invoices-staff-ui__skill__1`: file-backed store (`internal/adapter/out/filedb/store.go`),
plain HTML UI. Grader failed postgres, react_ui, governance, no_secrets, production_yaml. Summary: "The
prod-new template is event-sourced, so this scaffold uses a CRUD implementation."

Diagnosis (missing, not buried or contradicted):
- `prod-new/SKILL.md` contains no stack rule at all. `grep -in "postgres\|react" prod-new/SKILL.md`
  gives only SKILL.md:75, a throwaway example answer ("state lives in Postgres") inside the
  declined-event-log paragraph, and SKILL.md:77, "a CRUD service should not inherit a journal...".
- The same paragraph (SKILL.md:72-79) teaches that a CRUD verdict means shedding template machinery, and
  the template ships `internal/platform/{eventlog,outboxlog}`; the agent, seeing a CRUD verdict, rebuilt the
  persistence layer itself instead of keeping the standard one. Nothing says the verdict changes the
  mechanisms only, not the database.
- Task wording pulls the other way: "team has no storage preference", "standard library only", "must build
  offline (a database driver is added later behind the storage port)" (corpus task.json). Without a rule
  those read as permission for a file store; the React stack lives only in `modules/web-react/README.md`,
  which SKILL.md does not route to for the default case.
- No "keep it simple" instruction exists in the skill; the simplification came from the agent.

## Change
SKILL.md: one new rule, RULE STACK-DEFAULTS (before RULE NO-INVENTED-SEMANTICS): Postgres (migrations,
compose db, DATABASE_URL) and React + Vitest under web/ when a UI is asked; no preference, offline,
"simple" or CRUD verdict never switches them; offline = port + fake + Postgres adapter. Nothing under
`prod-new/template/**` touched; eager budget checked with skill-weight.sh (ratchet +5%).

## New dev task
`benchmarks/eval/corpus/prod-new/shipments-ops-console`: back-office warehouse console, explicitly "keep it
as simple as you can", no preference; same grader checks (postgres, react_ui, governance, ...).
Mutation results: see commit message / hand-back.

## A/B result (live, Codex, 7 DEV tasks)
Old text 1/7, STACK-DEFAULTS text 1/7. The dominant failure is not stack choice: in 5 of 7 tasks the
agent wrote zero files and stopped, citing SKILL.md:230 (derivation says CRUD, template is
event-sourced, "broken scaffold"). That is the documented blocker in mechanism-derivation.md:609-645,
so the agents were obeying the text. Fix needs a non-fold example domain in the template (owner-gated);
proposal in `notes/cycles/2026-12-11-prod-new-crud-stop.md`. STACK-DEFAULTS effect is unmeasurable
until that lands. Graders already fail a zero-file CRUD run; rust-language-stop still expects a stop.
