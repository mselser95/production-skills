# <SERVICE>

A Node.js 26 (LTS) backend in TypeScript with a hexagonal layout and one worked example, a units ledger
(deposit, withdraw, idempotent by event id). Same capability, contract and metric names as the other
service templates (Go, Rust, Python), so a dashboard or alert written for one serves all.

Owner: <OWNER>.

## Run

```
SVC_API_TOKEN=<32+ url-safe chars> node src/main.ts     # no build step: Node strips the types
```

| route                                  |                                                     |
| -------------------------------------- | --------------------------------------------------- |
| `GET /healthz`                         | process alive, no dependency check                  |
| `GET /readyz`                          | 200, or 503 while draining on SIGTERM               |
| `GET /metrics`                         | Prometheus text exposition                          |
| `GET /v1/balance`                      | `{"balance":"10.50"}`                               |
| `POST /v1/deposits`, `/v1/withdrawals` | bearer token; body `{"amount":"12.34","id"?:"..."}` |

Config (read only in `src/platform/config.ts`): `SVC_HOST` (127.0.0.1), `SVC_PORT` (8080),
`SVC_API_TOKEN` (required, 32+ chars), `SVC_REVISION`, `SVC_LOG_LEVEL`, `SHUTDOWN_DRAIN_MS` (0),
`SHUTDOWN_TIMEOUT_MS` (10000). SIGTERM/SIGINT: `/readyz` flips to 503, wait the drain, `server.close()`, wait up
to the timeout, then `closeAllConnections()`; an uncaught error drains and exits 1, never resumes.

## Recovery

At start `LedgerService` rebuilds its state from the journal (`EventStore.load()`) with `recover` (`src/domain/ledger.ts`). Only
admitted events are ever appended and the applied-id set is unbounded (no window, no trimming), so every entry must apply: the first
one that is malformed (null, wrong shape or types, an unknown event type), that the rules refuse (invalid id or amount, an uncovered
withdrawal, past the ceiling) or whose id was already folded is corruption. Recovery throws `RecoveryError` naming the entry index
and its id, never an amount (an id that is not a valid id is not echoed), and returns no partial state.

`Event` refuses a type that is not exactly one of the `EventType` members (`InvalidEvent`), and `apply` handles each kind in an
exhaustive `switch` with a `never` check (a new kind does not compile until it is handled) and refuses any other value with
`InvalidEvent`, never as a withdrawal. The only lenient fold, `replay` (a pure fold the property tests use), lives in
`tests/support/ledgerFold.ts`, not in `src/`; the dependency-cruiser rule `src-not-to-tests` and a boundaries test refuse any
import of `tests/` from `src/`, so production code can only rebuild through the strict `recover`.

Failure mode at boot: `build` recovers before any server exists, and `main` runs `build` before it installs a handler or listens, so
a start-up failure ends the process before anything listens, with one line on stderr and a distinct exit code from one small
mapping (`startupExitCode` in `src/main.ts`): a bad configuration prints `ConfigError: ...` and exits `2` (`EXIT_CONFIG`), a corrupt
journal prints `RecoveryError: journal is corrupt: entry <index> (id "<id>") ...` (never an amount) and exits `3` (`EXIT_RECOVERY`).
Any other error is a bug: it stays uncaught and exits `1` with its stack, so `1` never means a configuration problem. Exit codes are per template (Python: configuration `2`, abandoned
requests `3`, recovery `4`; .NET: configuration `2`, recovery `3`), so an orchestrator that alerts on a code reads it per language.
There is no state in which the service is up with a partial ledger. During a long recovery the process is
alive but nothing listens yet, so an orchestrator's liveness, readiness and startup probes all see connection refused, not a 503:
size the startup probe to `auto_recovery.recovery_bound` in `production.yaml`. After a failed recovery the probes keep failing and
the restart loop begins; fix the journal, do not raise the probe's tolerance.

Not proven: a durable `EventStore` adapter (the shipped `MemoryStore` cannot be corrupt across processes; the corrupt journals in
the tests are injected through the port), and a crash between the journal append and the state advance (the in-memory state is lost
with the process; the journal is the truth on the next start).

## Layout

```
src/domain/    pure: money (bigint minor units), ledger decision function, errors
src/app/       use cases + ports (Clock, IdGenerator, EventStore, Recorder)
src/adapters/  inbound/ (node:http + zod, strict JSON) and outbound/ (memory store)
src/platform/  config, clock, ids, logger (pino), recorder (Prometheus text), shutdown
src/main.ts    the composition root
observability/ emitted-metrics.yaml, spans.yaml: the contract tests/contract/ checks both ways;
               alerts/node.rules.yml + its promtool test, RUNBOOK.md, image.lock (the promtool pin)
```

## Alert rules

Alert rules (promtool-tested, pinned in `observability/image.lock`): `observability/alerts/node.rules.yml`; per-alert runbook: `observability/RUNBOOK.md`.
These promtool cases run only in the scaffolding repository's CI; a generated repo runs them from the unit directory with
`docker run --rm --network none -v "$PWD/observability/alerts:/t:ro" --entrypoint promtool quay.io/prometheus/prometheus:v3.16.0@sha256:9332054523223e2ddc18d8101799d54a4a8d823b030c53216f063a6c117773cd test rules /t/node.rules.test.yml` (the pin is `observability/image.lock`).

## Gates

```
make check-fast   # lock, ESLint strictTypeChecked, Prettier, tsc 7 --noEmit, dependency-cruiser, vitest
make verify       # check-fast + native type-stripping load of every file + osv-scanner audit
```

Every recipe runs in the Node image pinned by digest in `image.lock` (`gates/in-node.sh`: 1 cpu, 1 GiB,
non-root, `--init`). `NODE_NATIVE=1` skips docker when already inside a Node 26 image (unset or 0 otherwise; any other value exits 2).
There is no cache: every gate step installs from the lockfile into a throwaway directory with
`--ignore-pnpmfile --ignore-scripts`, and the unit is mounted read-only.

No scheduled runs: the workflow `node-unit.yml` has no `schedule:` trigger, and the module check (rule `workflow-schedule`) refuses one. The osv-scanner audit that a nightly run used to repeat runs inside `make verify` on every pull request and push, so an advisory published after the last push is not caught until the next one. A team that wants a nightly audit adds a schedule in its OWN repository, knowingly (the check refuses it until that clause is dropped there).

- **Two TypeScripts, on purpose.** typescript-eslint needs TypeScript's JS API, which TypeScript 7 (native
  compiler) does not ship, so ESLint and the contract test use `typescript` 6.0.3, and the type gate is
  `typescript-native` (`npm:typescript@7.0.2`, `pnpm run typecheck`). Drop the alias when typescript-eslint
  supports 7.
- **Standalone pnpm project.** `package.json`, `pnpm-lock.yaml` and `pnpm-workspace.yaml` are in this
  directory, not in the monorepo workspace globs; the workspace file makes this directory its own root.
  Install policy matches the monorepo root: exact pins, `minimumReleaseAge` 7 days, strict peers, no install
  scripts (`onlyBuiltDependencies: []`), `trustPolicy: no-downgrade`.
- **Not gated:** coverage thresholds, mutation testing, an OpenTelemetry exporter (spans are call-site-checked
  only), the Node `--permission` model (documented opt-in), container image scanning.
