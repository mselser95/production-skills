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

## Layout

```
src/domain/    pure: money (bigint minor units), ledger decision function, errors
src/app/       use cases + ports (Clock, IdGenerator, EventStore, Recorder)
src/adapters/  inbound/ (node:http + zod, strict JSON) and outbound/ (memory store)
src/platform/  config, clock, ids, logger (pino), recorder (Prometheus text), shutdown
src/main.ts    the composition root
observability/ emitted-metrics.yaml, spans.yaml: the contract tests/contract/ checks both ways
```

## Gates

```
make check-fast   # lock, ESLint strictTypeChecked, Prettier, tsc 7 --noEmit, dependency-cruiser, vitest
make verify       # check-fast + native type-stripping load of every file + osv-scanner audit
```

Every recipe runs in the Node image pinned by digest in `image.lock` (`gates/in-node.sh`: 1 cpu, 1 GiB,
non-root, `--init`). `NODE_NATIVE=1` skips docker when already inside a Node 26 image (unset or 0 otherwise; any other value exits 2).
There is no cache: every gate step installs from the lockfile into a throwaway directory with
`--ignore-pnpmfile --ignore-scripts`, and the unit is mounted read-only.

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
