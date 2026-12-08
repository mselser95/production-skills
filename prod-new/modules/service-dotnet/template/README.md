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

## Recovery

At start `LedgerService` rebuilds its state from the journal (`ILedgerLog.Load`) with `LedgerRules.Recover`. Only admitted events are
ever appended, so every entry must apply: the first one the rules refuse (invalid, an uncovered withdrawal, past the ceiling, or an
id already seen) is corruption, and recovery fails with `RecoveryException` naming the entry index and id (never an amount; an id that
is not a valid id is not echoed). `ServiceHost.Build` resolves the service before the listener exists, so a corrupt journal ends the
process: stderr `recovery error: ...`, exit code 3 (a bad config is exit 2). There is no state in which the service is up with a
partial ledger. A null journal entry is the same fault (invalid, no id). Recovery runs before the port opens, so during a long
recovery a probe sees a refused connection, not a 503: an orchestrator's startup probe must allow at least the recovery time before
it gives up and restarts the process. The applied-id set is unbounded here, so a journalled duplicate is a contradiction of the service's own invariant,
not something a window forgot.

Not proven: the contract entry `recovery_rebuild_from_log` has no clause text, so "a journal that cannot be rebuilt fails recovery" is
covered by its plain meaning only; the exit code is tested through `BootFailure.Of` (the template has no process-level test of the
built entry point); a durable `ILedgerLog` adapter (the shipped `MemoryLog` cannot be corrupt across processes), and a crash between the
journal append and the state advance (the in-memory state is lost with the process; the journal is the truth on the next start).

## Gates

`make check-fast`: hermetic preflight, restore in locked mode, `dotnet format --verify-no-changes`, build
with warnings as errors, every unit, property, boundary and HTTP test. `make verify`: check-fast, the
boundary lane, Stryker.NET mutation thresholds, and the vulnerable-package audit (network, fails closed).
`make relock` is the only target that rewrites `packages.lock.json`. NOT gated: SBOM generation, coverage
thresholds, trimming and ReadyToRun.

## Alert rules

Alert rules (promtool-tested, pinned in `observability/image.lock`): `observability/alerts/dotnet.rules.yml`; per-alert runbook: `observability/RUNBOOK.md`.
The template exports no HTTP request metric, so the rules cover `svc_commands_total` and `svc_build_info` only.
These promtool cases run only in the scaffolding repository's CI; a generated repo runs them from the unit directory with
`docker run --rm --network none -v "$PWD/observability/alerts:/t:ro" --entrypoint promtool quay.io/prometheus/prometheus:v3.16.0@sha256:9332054523223e2ddc18d8101799d54a4a8d823b030c53216f063a6c117773cd test rules /t/dotnet.rules.test.yml` (the pin is `observability/image.lock`).

## Changing the unit (day-two work, and the command that follows each change)

Pinned infrastructure (`Makefile`, `unit.mk`, `Dockerfile`, `.dockerignore`, `gates/in-dotnet.sh`, `gates/audit.sh`,
`.github/workflows/dotnet-unit.yml`, `Directory.Build.props`, `.editorconfig`, `tests/.editorconfig`, `nuget.config`,
`global.json`, `BannedSymbols.txt`, `tests/BannedSymbols.Tests.txt`, `tests/Svc.Tests/Support/UnitFiles.cs`, `image.lock`, `.config/dotnet-tools.json`, both `stryker-*.json`) is held by a
sha256 table in `gates/unit-check.sh`. Editing one of them without updating its pin fails the check with
`<file> is pinned infrastructure`. After a deliberate edit run **`make repin`**: it recomputes the table, prints
every pin that moved (`file old -> new`), and rewrites `gates/unit-check.sh`; the reviewer reads that diff.

| I want to | touch | then run |
|-----------|-------|----------|
| add a NuGet package | `Directory.Packages.props` (`<PackageVersion Include Version>` exact) and the project's `<PackageReference Include>` (no Version) | `make relock`, commit the four `packages.lock.json` |
| add a source file | a `.cs` file under the right zone project (core: no I/O, clock, env, reflection; no `*.g.cs`, no `<auto-generated>`) | `make check-fast` |
| add a project or test project | a new `.csproj` under `src/` or `tests/`, `Svc.slnx`, and the pinned lists in `gates/unit-check.sh` (`CSPROJ`, `GRAPH`, `LOCKS`) | `make relock`, `make check-fast`; the zone graph must stay core <- orchestration <- shell |
| add an environment variable | `ServiceConfig.cs` (the one reader, `Keys` and parsing), the README table, `ConfigTests.cs` | `make check-fast` |
| add an endpoint | `ServiceHost.cs`, a test in `tests/Svc.Tests/Http/`, a `production.yaml` clause if it carries a contract | `make check-fast` |
| add a metric or a span | the instrument/source in `src/`, the manifest in `observability/` (`help:` for metrics) | `make check-fast` |
| change a pinned file (CI, Dockerfile, props, thresholds, bans) | that file | `make repin`, commit both |
| bump the SDK or a base image | `global.json`, `image.lock` (digest), `Dockerfile` if needed | `make repin`, `make verify` |

## What protects the gates

The check pins the workflow and the gate scripts by content, so a PR that edits them must also edit the pin table.

No scheduled runs: the workflow `dotnet-unit.yml` has no `schedule:` trigger, and the module check (rule `workflow-schedule`) refuses one. The dependency audit that a nightly run used to repeat runs inside `make verify` (`audit` is one of its lanes) on every pull request and push, so an advisory published after the last push is not caught until the next one. A team that wants a nightly audit adds a schedule in its OWN repository, knowingly (the check refuses it until that clause is dropped there).
On every pull request the workflow runs `gates/base-check.sh` against the base ref and FAILS (it does not annotate): `gates/unit-check.sh` must hold exactly one pin table (a second, fake table is refused; rows follow a strict grammar), everything outside that table, the origin table included, must be byte-identical to the base copy, the pinned file set must be the base's, and no pin digest may move in a unit change (pinned infrastructure changes in the module and the unit is re-assembled). `make repin` rewrites digests only, never the origins (SDK and runtime image repositories, the package source), which a reviewed module change alone can move.

Threat model of the test verdict. THREE layers that fail independently guard what a test may EXPRESS. The LOAD-BEARING one is the compiled-level ban list: `Microsoft.CodeAnalysis.BannedApiAnalyzers` (pinned in `Directory.Packages.props`) reads `BannedSymbols.txt` and, for every test project, `tests/BannedSymbols.Tests.txt` (wired in `Directory.Build.targets` on `IsTestProject`; `N:` namespace entries are supported and proven by a real build: `Xunit.Sdk`, `Xunit.Abstractions`, `TestFrameworkAttribute`, the orderer attributes, reflection types, `Activator`, `Environment`, `Process`, `AppDomain`, `ModuleInitializerAttribute`, file and pipe and socket types, `Thread`, `Marshal`). It works on RESOLVED symbols, so no spelling trick (unicode escapes, verbatim identifiers, global usings, aliases) reaches a banned symbol without RS0030, which `.editorconfig`/`tests/.editorconfig` raise to ERROR; the check refuses `#pragma warning disable`, `SuppressMessage`, `NoWarn`, `AdditionalFiles`, any extra `.editorconfig`/`.globalconfig`/`BannedSymbols*.txt`, and pins the list, both editorconfigs and the wiring by digest. The one file exempt from the ban list is the pinned `tests/Svc.Tests/Support/UnitFiles.cs` (a per-file section in `tests/.editorconfig` naming exactly that path), which exposes only narrow read-only functions (an observability manifest by name, the referenced assembly names of a type, the ProjectReference names of a product project); a contributor test cannot opt itself in. Above it, rule `spelling` refuses a backslash, `@` or non-ASCII character outside string/char literals and comments (a small tokenizer aware of regular, verbatim, raw and interpolated strings, chars and comments), and project-props holds `<Using>` items to the `using` allowlist while `global using` is refused in test sources. The text layer (rule `test-sources`, an allowlist over the test sources) stays as defence in depth: `using` directives and qualified names from a named list (never `Xunit.Sdk`, `Xunit.Abstractions`, `Xunit.v3`), no `[assembly:]`/`[module:]` attribute (so no custom test framework, runner configuration or module initializer), no static constructor, base types and interfaces of test types only from a short list (none, `IDisposable`, `IAsyncDisposable`, `IAsyncLifetime`, `IClassFixture`, the unit's own types), no process, environment, thread, `dynamic`, `Activator` or native-interop access, no file or reflection access, no `/proc`, temp or `gates/` literal, and no runner/props/targets files under `tests/`. The test files that need `typeof` (`Architecture/BoundaryTests.cs`), the observability test and the helper `Support/UnitFiles.cs` are exempt BY FILE and pinned by digest; editing one moves a pin, which the base-ref check refuses in a unit change. Types named like a framework, base-library or unit type, `Skip` as an attribute property or `Assert.Skip*`, and custom Fact/Theory attributes are refused (rule `test-types`; LINQ `.Skip(n)` is not a skip). Around that layer: the gate files, Makefile, props and configs are mounted read-only for every lane, and for the test lanes `src/` and the test project's `obj/` and `bin/` are read-only too (a test cannot rewrite a core source or drop a `*.props` under `obj/` that a later lane would import; native mode, used inside the SDK image in CI, has no such mount). The TRX report is written by the vstest host inside the container, the same process tree as the tests: it is NOT sealed. The parent cross-checks it against the console summary it captured itself and the exit status, and requires the set of test methods parsed from the sources to equal the executed set, every one passed, none skipped (rule `results`). The canary lane (`make canary`, part of `verify`) runs the suite on a private copy whose core carries one pinned breaking edit and requires a failure; it catches a suite that cannot fail, and a test that can read the core can detect it. WHAT REMAINS: a fire-and-forget assertion (`Task.Run(() => Assert...)` that is never awaited) can be missed by the test that spawned it, and no text rule catches it; APIs that are not on the ban list (the list is a denylist over symbols: a symbol nobody thought of is open), the pinned helper's own reach, and native mode without read-only mounts; arbitrary C# that fits the allowlist (loops, allocation, the unit's own types, the assertion API) runs unsandboxed in the test host, and the allowlist is a source-level scan, not an analyzer on the compiled assembly. An attacker who gets code past that rule can forge the verdict, which is why the rule, `gates/` and the workflow are pinned infrastructure covered by the base-ref check, CODEOWNERS on `gates/` and `.github/` (or a required workflow): the workflow file itself comes from the head of a pull request, and the base-ref step runs the BASE copy of `gates/base-check.sh` (the head copy runs only when the base has none).
check is review: **require CODEOWNERS on `gates/`, `.github/`, `Makefile` and `unit.mk` and enable branch
protection that requires that review.** This is a required repository setting and is NOT enforced by code here (the
assembler has no per-module CODEOWNERS entry that reaches the repository root). The workflow never goes green by
skipping: in the single layout a missing `Svc.slnx` or `image.lock` fails the job; only a monorepo-shaped root
(a `services/` directory, none of the unit files) skips, and a monorepo's own CI decides which units run by calling
the workflow with `working-directory`.
