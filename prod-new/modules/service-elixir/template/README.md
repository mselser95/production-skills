# <SERVICE>

An Elixir service on the BEAM, born at the standard: a small units ledger (deposit, withdraw, balance, an idempotency
window) in three zones, an HTTP surface with health, readiness, metrics, structured logs and trace propagation, and
every gate wired in `make` and in CI. Replace the ledger with your own domain; keep the shape and the gates.

## Zones

| zone | where | what it may use |
|---|---|---|
| core | `lib/service/core` | pure functions and values: `Ledger.decide/3`, `Event`. No process, no clock, no I/O, no environment |
| orchestration | `lib/service/orchestration` | the core, OTP (`GenServer`) and three ports (`EventStore`, `Telemetry`, `Readiness`): the single-writer `LedgerServer` and its bounded FIFO `SeenWindow` |
| shell | `lib/service/shell` | everything else: Plug and Bandit (HTTP), `:telemetry`, logs, config, the supervision tree, the application |

The rules are judged on COMPILED code (`test/support/arch.ex` reads every module's BEAM imports chunk, so a call with no
`import`, an alias or a macro expansion is seen) and by `mix xref graph --format cycles`. `test/architecture/negative_test.exs`
plants a violation of each family and requires it to be caught, with an honest module as the control.

## Behaviour

- `Ledger.decide/3` returns `{:applied | :duplicate | :rejected | :invalid, ledger}`; balance never goes negative, the
  sum of applied events is conserved, a re-delivered id changes nothing, the balance is capped at the signed 64-bit maximum.
- `LedgerServer` journals BEFORE it advances the state; a failing journal leaves the state unchanged (`{:error, {:journal, _}}`,
  counted as `failed`, HTTP 503) and never takes the writer down; a failing counter neither hides that failure nor undoes
  an applied command. Recovery is ONE code path: when the writer starts, and so after a crash, it folds the store's
  `events/1` into the balance and the window and publishes the balance once, journaling nothing. The journal is the truth:
  EVERY entry is applied, the idempotency window is not consulted (an id may legitimately appear twice, having left the
  window between its two applications), and an id seen again moves to the back, so the window keeps the last N distinct ids in
  the order of their LAST occurrence. An entry the core does not admit (an invalid event, an overdraft, a deposit past the cap,
  something that is not an event) stops the writer with `{:journal_refused, index, id}` (position and id, never amounts) and
  publishes nothing. `recover/2` is the same fold, run from an empty ledger and window (it RESETS: it never folds onto
  existing state, so recovering the same journal twice is harmless) and returns that error before stopping the writer. The supervision tree is `:one_for_one` over metrics,
  readiness, a data supervisor and the listener, so a crash of the metrics or readiness agent never touches the journal;
  the data supervisor is `:rest_for_one` over [store, writer]: a crashed store restarts the writer too, a crashed writer
  leaves the store alone. FAIL FAST: a journal the writer cannot fold (any entry the core refuses) crashes it on every start; after
  3 restarts in 5 s the data supervisor gives up, then the top one does, and the application stops (a release exits non-zero)
  rather than serving an empty ledger. The operator sees the writer's "terminating" reports repeat, then the application stopping. The journal here is an in-memory stand-in (unbounded, lost with its process, so a store crash
  rebuilds an empty ledger); a real store must append durably before `:ok`, return events in order and keep recovery bounded.
- The writer is a single mailbox and the only queue: a slow journal makes callers wait while requests pile up behind it.
  There is no admission control and no backpressure beyond the call timeout (`SVC_CALL_TIMEOUT_MILLIS`, default 5000): a request whose writer is restarting
  (`:noproc`) or does not answer in time is shed with 503 and `{"error":"unavailable"}` and a log line, but its message may
  still be processed later if it was already queued. Put a limit in front (a load balancer, a connection cap) before relying on this.
- Spans: the HTTP span and the ledger span are `:telemetry` events `[:service, :span, :stop]` carrying `trace_id`; the ledger
  span's `parent_id` is the HTTP span's id, whose own `parent_id` is the caller's span from `traceparent`.
- The idempotency window is a bounded FIFO of applied ids (`SVC_IDEMPOTENCY_WINDOW`, default 100000, at most 1000000);
  size it above your clients' retry horizon, counted in events, not seconds.
- HTTP: `GET /healthz`, `/readyz` (503 while the writer is recovering or after a recovery failed, and while draining; 200 only once the journal is folded), `/metrics` (Prometheus text), `/balance`; `POST /deposit` and
  `/withdraw` with `?id=&amount=` answer 200 (applied, duplicate), 409 (rejected), 400 (invalid), 503 (journal down);
  405 and 404 otherwise. `traceparent` is continued and returned.
- SIGTERM: readiness drops first, `SVC_DRAIN_MILLIS` passes, then the listener stops accepting and finishes the requests in
  flight (up to `SVC_SHUTDOWN_MILLIS`).

Environment (read in `lib/service/shell/config.ex` only; a bad value names the variable, never the value):
`SVC_HOST` (127.0.0.1), `SVC_PORT` (8080), `SVC_REVISION` (dev), `SVC_DRAIN_MILLIS` (2000), `SVC_SHUTDOWN_MILLIS` (10000),
`SVC_IDEMPOTENCY_WINDOW` (100000, at most 1000000), `SVC_CALL_TIMEOUT_MILLIS` (5000, between 100 and 60000: how long an HTTP
request waits for the writer before it is answered 503).

## Alert rules

Alert rules (promtool-tested, pinned in `observability/image.lock`): `observability/alerts/elixir.rules.yml` with its tests in `elixir.rules.test.yml`; one runbook section per alert in `observability/RUNBOOK.md`.
The set is the same in every service template, so one dashboard or alert file serves them all; thresholds are conventions, tune them per service. Run the tests (the pin is `observability/image.lock`):

`docker run --rm --network none -v "$PWD/observability/alerts:/t:ro" --entrypoint promtool quay.io/prometheus/prometheus:v3.16.0@sha256:9332054523223e2ddc18d8101799d54a4a8d823b030c53216f063a6c117773cd test rules /t/elixir.rules.test.yml`

Required metrics (the series the rules select; each is in `observability/emitted-metrics.yaml` and exported by this template):

- `svc_build_info`
- `svc_commands_total`
- `svc_ready`

| Alert | Series | Severity |
|-------|--------|----------|
| SvcMetricsAbsent | `svc_build_info` | page |
| SvcNotReady | `svc_ready` | warning |
| SvcCommandsFailedRatioHigh | `svc_commands_total` | page |
| SvcJournalAppendFailing | `svc_commands_total` | page |
| SvcCommandsRejectedRatioHigh | `svc_commands_total` | warning |
| SvcCommandsInvalidRatioHigh | `svc_commands_total` | warning |

No latency alert: the template exports no histogram or summary, and none is invented here. No restart or crash-loop alert: the runtime exposes no process start-time series (the exposition carries no JVM or process series); a crash loop shows as restarts in your orchestrator and as `SvcMetricsAbsent` flapping.
No duplicate-ratio alert: a re-delivered id is the idempotency contract working. No idempotency-window alert: the window is a count, and no metric reports its fill.


## Gates

Everything runs in the Elixir image pinned by digest in `image.lock`, through `gates/in-elixir.sh`: non-root, read-only
root filesystem, no capabilities, bounded cpu, memory and pids.

```
make deps         # the ONLY online step: Hex + rebar3 (gates/install-tools.sh checks both against image.lock; the Dockerfile runs
                  # the same script), fetch the locked packages, compile them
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

- Recovery is NOT proven against a real store: a journal larger than memory, a store that returns events out of order or with
  gaps, or a partial write at its tail are not modelled (the in-memory stand-in cannot lose a tail). A re-seen id costs O(window)
  in the replay (queue filter), so a journal that repeats ids a lot against a large window is slow to recover. A refused
  `recover/2` stops the writer and the supervisor's crash report prints the call's last message, which is the journal itself
  (amounts included): do not send a sensitive journal through `recover/2`; the startup path never logs one.
- Readiness during recovery is proven for the writer's own start and `recover/2`; the supervisor-level behaviour of a store crash
  mid-recovery and the time recovery takes on a large journal are not measured.
- No exporter for spans or metrics beyond `/metrics`: spans are `:telemetry` events, nothing leaves the process.
- No coverage figure and no mutation score are claimed. The tests prove behaviours, the check proves they are cited.
- Unlike the Kotlin template, `check-fast` does not run the contributor tests with the unit mounted read-only, and has no
  canary run: a test can write into the unit directory. The gate is a developer and CI guard, not a sandbox.
- The `Dockerfile` is not built by any gate (it needs the network for `mix deps.get`).
- CI: one job, cache of `.mix-home`, `deps` and `_build` keyed on `mix.exs`, `mix.lock` and `image.lock`. Measured on a laptop through
  Docker Desktop: a cold `make deps` takes about 4 to 5 minutes, a cached `make check-fast` about 15 seconds (CI hardware
  was not measured); `check-fast` removes only this application's own build, so a restored cache is used. The 10-minute timeout covers a cold run.
- Releases run with the BEAM's default scheduler and memory settings; tune them from a measured profile.
