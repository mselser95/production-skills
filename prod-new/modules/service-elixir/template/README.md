# <SERVICE>

An Elixir service on the BEAM, born at the standard: a small units ledger (deposit, withdraw, balance, an idempotency
window) in three zones, an HTTP surface with health, readiness, metrics, structured logs and trace propagation, and
every gate wired in `make` and in CI. Replace the ledger with your own domain; keep the shape and the gates.

## Zones

| zone | where | what it may use |
|---|---|---|
| core | `lib/service/core` | pure functions and values: `Ledger.decide/3`, `Event`. No process, no clock, no I/O, no environment |
| orchestration | `lib/service/orchestration` | the core, OTP (`GenServer`) and two ports (`EventStore`, `Telemetry`): the single-writer `LedgerServer` and its bounded FIFO `SeenWindow` |
| shell | `lib/service/shell` | everything else: Plug and Bandit (HTTP), `:telemetry`, logs, config, the supervision tree, the application |

The rules are judged on COMPILED code (`test/support/arch.ex` reads every module's BEAM imports chunk, so a call with no
`import`, an alias or a macro expansion is seen) and by `mix xref graph --format cycles`. `test/architecture/negative_test.exs`
plants a violation of each family and requires it to be caught, with an honest module as the control.

## Behaviour

- `Ledger.decide/3` returns `{:applied | :duplicate | :rejected | :invalid, ledger}`; balance never goes negative, the
  sum of applied events is conserved, a re-delivered id changes nothing, the balance is capped at the signed 64-bit maximum.
- `LedgerServer` journals BEFORE it advances the state; a failing journal leaves the state unchanged (`{:error, {:journal, _}}`,
  counted as `failed`, HTTP 503) and never takes the writer down; a failing counter neither hides that failure nor undoes
  an applied command. `recover/2` rebuilds balance and window from the journal, journals nothing and publishes the balance once.
- The idempotency window is a bounded FIFO of applied ids (`SVC_IDEMPOTENCY_WINDOW`, default 100000, at most 1000000);
  size it above your clients' retry horizon, counted in events, not seconds.
- HTTP: `GET /healthz`, `/readyz` (503 while draining), `/metrics` (Prometheus text), `/balance`; `POST /deposit` and
  `/withdraw` with `?id=&amount=` answer 200 (applied, duplicate), 409 (rejected), 400 (invalid), 503 (journal down);
  405 and 404 otherwise. `traceparent` is continued and returned.
- SIGTERM: readiness drops first, `SVC_DRAIN_MILLIS` passes, then the listener stops accepting and finishes the requests in
  flight (up to `SVC_SHUTDOWN_MILLIS`).

Environment (read in `lib/service/shell/config.ex` only; a bad value names the variable, never the value):
`SVC_HOST` (127.0.0.1), `SVC_PORT` (8080), `SVC_REVISION` (dev), `SVC_DRAIN_MILLIS` (2000), `SVC_SHUTDOWN_MILLIS` (10000),
`SVC_IDEMPOTENCY_WINDOW` (100000).

## Gates

Everything runs in the Elixir image pinned by digest in `image.lock`, through `gates/in-elixir.sh`: non-root, read-only
root filesystem, no capabilities, bounded cpu, memory and pids.

```
make deps         # the ONLY online step: Hex + rebar3 (checked against image.lock), fetch the locked packages, compile them
make check-fast   # preflight, then OFFLINE (--network none): mix format --check-formatted, compile --warnings-as-errors,
                  # deps.get --check-locked, architecture, mix test. Reads the runner's summary, refuses a skipped test
make verify       # check-fast, then the SBOM (mix sbom.cyclonedx -> bom.json) and the osv-scanner audit of mix.lock (online)
make fmt | offline-test | lock-write | image
```

`make preflight` (`gates/unit-check.sh`, python3 only) parses the pins, the lock, the image, the Makefiles, the zones, the
manifests and the workflow before anything is built. `security/known-bad-versions.tsv` is a dated in-repo floor of locked
versions with an advisory, not an audit; `make audit` is the audit.

Dependencies (each exact, locked with its outer checksum): `bandit` and `plug` (the HTTP server and its conn API, kept
small instead of a framework), `telemetry` (the BEAM's standard instrumentation API), `stream_data` (test only: the
property tests), `sbom` (dev only: the CycloneDX SBOM; its `hex_core` is forced to the fixed 0.22.0, see `mix.exs`).

## Not done in this module

- No exporter for spans or metrics beyond `/metrics`: spans are `:telemetry` events, nothing leaves the process.
- No coverage figure and no mutation score are claimed. The tests prove behaviours, the check proves they are cited.
- Unlike the Kotlin template, `check-fast` does not run the contributor tests with the unit mounted read-only, and has no
  canary run: a test can write into the unit directory. The gate is a developer and CI guard, not a sandbox.
- The `Dockerfile` is not built by any gate (it needs the network for `mix deps.get`).
- Releases run with the BEAM's default scheduler and memory settings; tune them from a measured profile.
