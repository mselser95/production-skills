# <SERVICE>

A C# / .NET 10 (LTS) service born at the standard: three zones, tracing and metrics from the first line,
health and readiness, config from the environment in one place, structured logs, graceful shutdown, a
chiseled non-root image pinned by digest.

## Zones (the compiler is the boundary)

| zone          | project              | may see               |
|---------------|----------------------|-----------------------|
| core          | `src/Svc.Core`       | nothing (no references, no packages) |
| orchestration | `src/Svc.Orchestration` | core                |
| shell         | `src/Svc.Shell`      | core, orchestration, the framework, OpenTelemetry |

Core cannot name a shell type because the project does not reference it; `BoundaryTests` and the check
script prove it from both sides.

## Configuration (read only in `src/Svc.Shell/Platform/ServiceConfig.cs`)

| variable              | default      | meaning |
|-----------------------|--------------|---------|
| `SVC_API_TOKEN`       | required     | bearer token for writes, at least 16 characters |
| `SVC_HOST`            | `127.0.0.1`  | listen address (the image sets `0.0.0.0`) |
| `SVC_PORT`            | `8080`       | listen port, 0 = ephemeral |
| `SVC_REVISION`        | `dev`        | build revision, label of `svc_build_info` |
| `SVC_LOG_LEVEL`       | `Information`| a `LogLevel` name |
| `SHUTDOWN_DRAIN_MS`   | `2000`       | time between not-ready and closing the listener |
| `SHUTDOWN_TIMEOUT_MS` | `10000`      | the host's total shutdown budget |
| `SVC_OTLP_ENDPOINT`   | unset        | OTLP/gRPC collector for traces and metrics; unset = no export |

## Endpoints

`GET /healthz` (liveness), `GET /readyz` (503 once shutdown starts), `GET /metrics` (Prometheus text),
`GET /balance`, `POST /deposit` and `POST /withdraw` (JSON `{"id","amount"}`, bearer token).

## Gates

`make check-fast`: hermetic preflight, restore in locked mode, `dotnet format --verify-no-changes`, build
with warnings as errors, every unit, property, boundary and HTTP test. `make verify`: check-fast, the
boundary lane, Stryker.NET mutation thresholds, and the vulnerable-package audit (network, fails closed).
`make relock` is the only target that rewrites `packages.lock.json`. NOT gated: SBOM generation, coverage
thresholds, trimming and ReadyToRun.
