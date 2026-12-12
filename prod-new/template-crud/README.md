# template-crud: the non-event-sourced example domain (slice 1 of 3)

Status: PARTIAL, not yet selectable. `SKILL.md` still says a CRUD scaffold cannot be produced; that
line changes only when slices 2 and 3 land (see `notes/cycles/2026-12-11-prod-new-crud-stop.md`).

An OVERLAY on `../template/`: same module path slots, same zones. Selecting the CRUD verdict means
removing the event-sourced example's set and copying this tree over the result.

Slice 1 (here, proven by building a scratch module of these files plus `domain/money.go`):
- `internal/domain/invoice.go`: a state machine over a current row (no `Apply`, no fold). The
  repository outcome errors live in domain so `adapter/out` need not import `app`.
- `internal/app/invoices.go`: `Service` + the `InvoiceRepository` port, no journal.
- `internal/adapter/out/invoicerepo/`: `Memory` (fake) and `SQL` (`database/sql`, Postgres `$n`
  placeholders; the root opens the pgx stdlib driver). `contract_test.go` runs ONE contract against
  both; the SQL leg uses an in-test driver keyed on the statement constants, so it proves argument
  order and RowsAffected/ErrNoRows handling, NOT that the SQL text is valid or atomic on Postgres.
- `regressions/2026-12-12-*/` + `internal/app/replay_corpus_test.go`: the corpus, driven through the
  real write path (`Service` -> port -> fake). Mutation: dropping `Memory.Create`'s duplicate guard
  turns both the contract and the corpus RED.
- `migrations/001_invoices.sql`.

Owed (slice 2): composition root (`cmd/<SERVICE>/main.go` without eventlog/outbox/relay), `e2e`
lane against Postgres (integration tag), CRUD `cmd` tests, architecture test, conformance kit and
ratified-invariant examples for the CRUD domain, `coverage-floors.txt` and `Makefile` guard lines.
Owed (slice 3): the selection script (events vs CRUD removal set), SKILL.md:230 and
mechanism-derivation.md "The blocker" rewrite, digest/golden/counts regeneration, and the
assembled-both-ways gate run.
