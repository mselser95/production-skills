# <SERVICE>

A Ruby 4.0 service: Rack 3 on Puma, three zones, tracing and metrics from the first request.

## Zones

| Zone | Directory | May use |
| --- | --- | --- |
| core | `lib/svc/core` | the Ruby core library only: pure decisions, no I/O, no clock, no floats |
| orchestration | `lib/svc/orchestration` | core, plus ports (journal, recorder) that the shell implements |
| shell | `lib/svc/shell` | everything: HTTP, config, logs, metrics, tracing, process lifecycle |

`gates/boundary.rb` parses every file with Ripper and refuses any constant, `require_relative`, dynamic
dispatch (`const_get`, `send`, `eval` ...) or global that crosses a zone. `test/architecture` adds the runtime
proof: core loads in a fresh process with no orchestration or shell file. What it cannot catch (Ruby constants
are open): names built from string pieces and resolved by something the denylist does not know, monkeypatching
from a gem, refinements, `method_missing`.

## Run

```
make check-fast     # frozen install, RuboCop, Steep (strict), zone gate, tests + coverage floor (about 2 minutes cold)
make verify         # check-fast + lock-check + lane coverage
make audit          # bundler-audit, OFFLINE against .advisory-db; `make audit-update` refreshes it (network)
make live           # builds the image, runs it non-root and read-only, probes health, drain and exit code
```

Every recipe runs in the pinned Ruby image (`image.lock`) through `gates/in-ruby.sh`;
`IN_RUBY_NETWORK=none` proves lint, types and tests need no network once the gems are installed;
`RUBY_NATIVE=1` skips docker when already inside Ruby 4.0.

## Configuration

Read in one place (`lib/svc/shell/config.rb`), validated at start; an error names the variable, never its value.

| Variable | Default | Meaning |
| --- | --- | --- |
| `SVC_WRITE_TOKEN` | required | bearer token for writes, 16-256 printable characters |
| `SVC_HOST` | `127.0.0.1` | bind address (the image sets `0.0.0.0`) |
| `SVC_PORT` | `8080` | listen port |
| `SVC_REVISION` | `dev` | build revision, the label of `svc_build_info` and the trace service version |
| `SVC_LOG_LEVEL` | `info` | `debug`, `info`, `warn`, `error` |
| `SVC_PUMA_WORKERS` | `0` | Puma worker processes; 0 = one process (see Concurrency) |
| `SVC_PUMA_THREADS` | `5` | Puma threads (min = max) |
| `SVC_DRAIN_DELAY` | `0` | seconds between readiness flipping to 503 and Puma closing the listener |
| `SVC_SHUTDOWN_TIMEOUT` | `25` | seconds Puma waits for in-flight requests before forcing |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | unset | when set, spans are exported over OTLP; unset = no export |

## Surface

`GET /healthz` (process up), `GET /readyz` (503 while draining), `GET /metrics` (Prometheus text),
`GET /v1/balance`, `POST /v1/deposit` and `/v1/withdraw` with `{"id": "...", "amount": "12.34"}` and a bearer token.
W3C `traceparent` is continued; spans: `observability/spans.yaml`; series: `observability/emitted-metrics.yaml`.

## Concurrency

The ledger and the metrics registry live in the process. Run ONE Puma process per instance
(`SVC_PUMA_WORKERS=0`) and scale threads and replicas. Workers > 0 would shard state and expose per-worker
metrics: move the state behind a durable journal and switch metrics to a multi-process exporter first.

## Gates

Gated: frozen lock with checksums, exact pins, digest-pinned images, lint and format, strict types, zone
boundary, unit + property + contract + architecture tests, line >= 95 % and branch >= 85 % coverage.
NOT gated: mutation testing (the maintained tool is commercially licensed; the coverage floor compensates),
the dependency audit inside `make verify` (it is its own target, offline database), OTLP export against a
collector, load behaviour. See `PRACTICES.md` in the module for the reasoning and reversal triggers.
