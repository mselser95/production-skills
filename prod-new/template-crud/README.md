# template-crud: the non-event-sourced example domain (slice 1 of 3)

Status: selectable. `prod-new/SKILL.md` (Phase 2, step 1 and "Stop only for an unsupported language
or store") and `prod-new/references/mechanism-derivation.md` ("Selecting the example") send a role-`none`
verdict here via `scripts/select-example.sh crud <dest>`. The sections below are the slice log; the
owed items they list are what a CRUD scaffold carries into its spec as open.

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

Slice 1b (proven in the same scratch module plus `go get github.com/jackc/pgx/v5@v5.13.0`, against a
local `postgres:17-alpine` (pinned by digest in the script)): `invoicerepo/sql_integration_test.go` (tag `integration`) runs the SAME
contract (`runRepositoryContract`, extracted from `TestRepositoryContract`, behaviour unchanged)
over the pgx stdlib driver with `migrations/001_invoices.sql` applied, plus an optimistic-concurrency
case (two updates from one version: the second is `ErrConflict`). `INTEGRATION_PG_DSN` unset FAILS the
test rather than skipping. Mutations, both RED: `AND version = $4` replaced by `AND $4::bigint IS NOT
NULL` (stale update succeeds); INSERT columns `status`/`amount` swapped. The overlay ships NO go.mod:
a CRUD service adds `github.com/jackc/pgx/v5 v5.13.0` to the template's own go.mod when it selects this
overlay (the tagged file does not compile without it; the default `go test ./...` does not see it).

Owed (slice 2): composition root (`cmd/<SERVICE>/main.go` without eventlog/outbox/relay), the Make/CI
wiring that starts a Postgres and exports `INTEGRATION_PG_DSN` for the integration lane, an `e2e` lane, CRUD `cmd` tests, architecture test, conformance kit and
ratified-invariant examples for the CRUD domain, `coverage-floors.txt` and `Makefile` guard lines.
Owed (slice 3): the selection script (events vs CRUD removal set), SKILL.md:230 and
mechanism-derivation.md "The blocker" rewrite, digest/golden/counts regeneration, and the
assembled-both-ways gate run.

## Slice 2a/3a: selection script and composition root (landed)

`prod-new/scripts/select-example.sh <events|crud> <dest>` assembles the scaffold. `events` is a plain
copy. `crud` copies `template/`, deletes the removal set (data in the script; a pattern matching nothing
FAILs the script, so the list cannot rot), overlays this directory (README excluded) and pins
`github.com/jackc/pgx/v5 v5.13.0` in `go.mod`/`go.sum` (placeholders and `cmd/<SERVICE>` are swapped for
legal names while `go get`/`go mod tidy` run, then restored). The removal set is the task's list PLUS the
files that cannot compile without the ledger: `internal/app/{effect_identity,invariants}.go`,
`internal/app/{tracing_contract,conformance_kit}_test.go`, `internal/domain/money_bench_test.go`,
`verification/{ratified/invariants,simulation/sim}_test.go`, `regressions/2026-08-17-*`.
`cmd/<SERVICE>/main.go` here is the CRUD root (Service over `invoicerepo.SQL` on pgx stdlib; health,
pprof, logs, traces; `DATABASE_URL` read in main, not in `config`).

Proven (placeholders substituted `acme/svc`): `crud` tree `go build`, `go vet` (also `-tags integration,e2e`),
`go test ./...` green (14 packages); `events` tree is byte-identical to a direct copy (`diff -r`).
Mutations: a path dropped from the set leaves the tree failing `go build` (`undefined: Ledger`); a
non-existent path FAILs the script (`removal-set entry matches nothing`).

Owed (next slice): gates RED on the crud tree, verbatim from `make` / `make verify-standard` there:
- `make e2e`: `missing e2e test: TestSvc_RealEventLogAndRealTCP_DepositAndWithdrawSurviveARestart`
- `make fuzz`: `missing fuzz target: FuzzDecodeRecord` (eventlog gone; `FuzzParseAmount` still exists)
- `make sim`: `simulation package failed to build` (no `verification/simulation` tests left)
- `make kill-durability`: docker build of `<SERVICE>-kill-durability` (event-log scenario, placeholder tag)
- `make coverage`: `package 'cmd/svc' has measured coverage but NO floor in scripts/coverage-floors.txt`
  (and floors for removed packages remain)
- `make check-fast`: fails (stale references to `./scripts/kill-durability.sh` etc. in the guards)
- verify-standard FAIL 25 / PASS 41 / NA 19, of which CRUD-specific: coverage + coverage-ratchet
  (`internal/app is 85.00%, below its floor of 93.00%`), `invariants-ratified` (`verification/ratified/
  has no tests`), `property-tests` (`no property tests found`), `integration-real-lane`
  (`INTEGRATION_PG_DSN is unset`, needs the Postgres lane), `benchmarks` (`no benchmarks`),
  `replay-corpus` (`no replay corpus`, the crud corpus is not under the dir the probe reads),
  `effect_journal_outbox`, `effect_journal_atomic`, `reconciliation`, `scalability:*`,
  `auto-recovery:self_recovery` (`cannot evaluate Test...`: named event-sourced tests are gone),
  `observability-contract-checked` (`./observability/spans.yaml` read by no test),
  `tracing-wired-in-prod` (`cmd/ names a tracer but never passes or assigns it`; the CRUD Service has no
  span port), `mechanisms-driven` (`5/7 declared mechanism(s) are NOT reachable from main`),
  `slo-objectives-ratified`, `load-baseline`, and the three `not probed` ratification dimensions.
  Environment-shaped, not CRUD-shaped (not checked against the events tree): `vuln-scan`,
  `workflow-definitions-valid`, `contract-artifacts` (PyYAML missing).
- Not yet done: `check-fast`'s `no-unfilled-slots` and the Makefile/AGENTS/CI still name the event
  scenarios; architecture test passes unchanged but has no rule for `invoicerepo`.

## Slice 2b: spec overlay, ratified invariants, property test, benchmark (landed)

`production.yaml` is overlaid (a CRUD service's honest spec): the event-sourced mechanisms are ratified
declines in `out_of_scope` with the CRUD property that removes them (`effect_journal_outbox`,
`effect_journal_atomic`, `reconciliation`, `bounded_boot`, `bounded_storage`, `egress_backpressure`,
`self_recovery`), `driven:` names `invoicerepo.NewSQL`/`app.NewService`, and the capability is `invoices`.
`verification/ratified/invariants_test.go` holds three invariants (legal transitions, duplicate create, stale
update), each with a package in `.prod/ratify-queue/` carrying an executable `non_vacuity_check`;
`select-example.sh` drops the two events packages. Plus `internal/domain/invoice_property_test.go` and
`invoice_bench_test.go`. Proven: `verify-standard` on the substituted crud tree FAIL 25 -> 11.
Still owed (not this slice): coverage floors, replay-corpus probe glob (`events.json`), integration lane DSN,
tracing wiring, observability manifest test, SLO objectives, load baseline.

## Slice 2b: Makefile gates green on the crud tree (landed)

`template-crud/Makefile` OVERLAYS the template's (a full copy with `e2e`, `fuzz`, `kill-durability`
edited; `sim` and `coverage` keep the template's recipe and are fixed by the files they read). Proven on
`select-example.sh crud` with placeholders substituted, each with a mutation that turns it RED:
- `make e2e`: `internal/e2e/invoice_api_integration_test.go` drives the new inbound adapter
  `internal/adapter/in/invoicehttp` (POST/GET /invoices, POST /invoices/{id}/status) over real TCP and
  real Postgres, incl. a "restart" over a fresh pool. `scripts/e2e-pg.sh` uses `INTEGRATION_PG_DSN` or
  starts a throwaway container from the LOCAL `postgres:17-alpine` (pinned by digest in the script) (never pulls) and removes it.
  Mutation: handler 404 -> 200 turns it RED.
- `make fuzz`: `FuzzInvoiceTransition`, `FuzzNewInvoice` (+ `FuzzParseAmount`), with an oracle written
  independent of the production table. Mutation: `issued -> draft` allowed turns it RED (a first version
  that read the production table as its oracle stayed GREEN under that mutation and was replaced).
- `make sim`: `verification/simulation/sim_test.go`, seeded random operations over Service+Memory checked
  against an independent model, plus seed reproducibility. Mutation: same transition mutation RED.
- `make coverage`: `scripts/coverage-floors.txt` overlay drops the four removed packages, adds
  `invoicerepo` 88, `invoicehttp` 98, and lowers `cmd/<SERVICE>` 27, `internal/app` 88, `observability` 94,
  `verification/conformance` 86 (each measured minus 2, comments in the file). Mutation: deleting the
  handler test takes `invoicehttp` to 0% and reds the ratchet.
- `make kill-durability`: still OWED and still RED on purpose, with a message saying why: its crud meaning
  (SIGKILL the service mid-write; committed rows survive, no half rows) needs a running service that
  serves the invoice API, but `cmd/<SERVICE>` builds the Service and wires no inbound transport yet.
  Next slice: mount `invoicehttp.New` in the root, then a container scenario against Postgres.
Not done: the `cmd` root does not mount `invoicehttp` yet; `make check-fast` guards and verify-standard
remain as listed above.

## Slice 2b: HTTP API mounted, tracing, span contract, kill-durability (landed)

- `cmd/<SERVICE>/main.go` mounts `invoicehttp.New(svc)` on `API_PORT` (default 8080, 0 = ephemeral; read in
  main like `DATABASE_URL`) with the health server's conventions: `ReadHeaderTimeout`, graceful shutdown,
  a panic recoverer, and W3C `traceparent` extraction into the request context. No request metrics yet.
- `app.Service` takes a consumer-side `SpanFunc` (`SetTracer`; no-op by default); spans `svc.invoice.create|move|get`
  (attr `invoice_id`); main passes `adaptTracer(tracer)`. `tracing-wired-in-prod` PASS.
- `observability/spans.yaml` (overlay) lists those spans; `internal/app/invoices_tracing_test.go` diffs it
  against the spans a Recording tracer sees, both directions. `observability-contract-checked` PASS.
- `make kill-durability` runs `scripts/kill-durability-crud.sh`: the real service binary (host process, built
  from the module) over a throwaway LOCAL `postgres:17-alpine` (pinned by digest in the script), SIGKILL mid write loop, restart, every
  acknowledged create/move present, no half row. Proves ack-after-commit, NOT Postgres's own fsync (Postgres
  is not killed). Does not build an image or pull.

Still owed from the list above: `invariants-ratified`, `property-tests`, `benchmarks`, `replay-corpus` probe
path, `integration-real-lane`, `mechanisms-driven`, `slo-objectives-ratified`, `load-baseline`, the
architecture rule for `invoicerepo`, the Makefile/AGENTS/CI scenario names. (`make e2e`, `fuzz`, `sim`,
`coverage` are green on the crud tree; `kill-durability` is no longer owed.)

## API authentication and bind (security default)

- The invoice API binds `127.0.0.1:$API_PORT` (default 8080). `API_ADDR` sets a full listen address.
- A non-loopback bind (including `:8080`) is REFUSED at start-up unless `API_AUTH_TOKENS` (comma-separated)
  or `API_AUTH_TOKENS_FILE` (one per line) supplies bearer tokens of >= 16 characters. When tokens are set the API
  requires `Authorization: Bearer <token>` even on loopback; wrong/missing is 401.
- The seam is `invoicehttp.Authenticator` (consumer-side port); `BearerTokens` is the shipped implementation
  (one `Equal` hashes both sides to SHA-256, then `crypto/subtle`; an AST fitness test bites `==`, `bytes.Equal` and raw-value subtle; no token in logs or errors). Health/pprof listeners are separate and unchanged.
- Authorization is owed: a valid token may touch every invoice. See `production.yaml` `write_surface_authn` and
  `authz_invariants`.
