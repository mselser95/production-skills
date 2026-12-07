# service-dotnet: practices and decisions

Each choice names what it was weighed against and the trigger that reverses it. Checked against vendor
documentation on 2026-12-07.

## Runtime and SDK

- **.NET 10, LTS.** Released 2025-11-11; the support policy page lists end of support 2028-11-14 (three years
  for LTS). .NET 8 and 9 ended support on 2026-11-10. .NET 11 (STS, released 2026-11-10) is supported to the
  same 2028-11-14 date but is a short-term release, so it is not the template default.
  Reversal trigger: the next LTS (.NET 12, expected November 2027) is released; move one year before 2028-11.
- **SDK pinned exactly** in `global.json` with `rollForward: disable` and `allowPrerelease: false`; the same
  version ships in the digest-pinned SDK image (`image.lock`). A different SDK on a laptop is refused instead
  of silently changing analyzers and compiler behaviour.

## HTTP style: minimal APIs, not controllers

The service has a handful of endpoints, no filters pipeline, no model-binding conventions, no views.
Minimal APIs keep the surface in one readable place (`ServiceHost.Map`) and avoid reflection-heavy controller
discovery. Reversal trigger: more than ~25 endpoints, or a need for shared per-controller filters, versioned
route groups with attribute routing, or generated OpenAPI per controller: move to controllers (or route groups
with endpoint filters) per bounded area, not wholesale.

## Compiler and analyzers (all errors, no exceptions by default)

- `Nullable=enable` and `TreatWarningsAsErrors=true` in `Directory.Build.props` only. A csproj may set none of
  them; the check script allowlists the properties a csproj may carry (`NoWarn` is not one).
- `AnalysisLevel=latest-all` plus `AnalysisMode=All`: every built-in .NET analyzer on, at the newest rule set,
  and `EnforceCodeStyleInBuild=true` so the style rules also run in `dotnet build`.
- Added analyzers, because the built-ins do not cover them: **Meziantou.Analyzer** (API-misuse rules: ordinal
  string comparison, regex timeouts, file-name-equals-type-name) and **Microsoft.CodeAnalysis.BannedApiAnalyzers**
  with `BannedSymbols.txt` (no ambient clock, randomness, GUID or environment read: the dependency is injected) and, for test projects only, `tests/BannedSymbols.Tests.txt` (no xunit extension surface, reflection, files, process: the compiled-level layer of the test-source defences).
  Not added: StyleCop (formatting is `dotnet format`'s job and overlaps), SonarAnalyzer (large, noisy, overlaps
  the two above at this size). Reversal trigger: a recurring defect class neither set can name.
- Switched-off rules are an allowlist in `.editorconfig` with a reason on each (`CA1303` localisation,
  `CA2007`/`MA0004` ConfigureAwait: ASP.NET Core has no synchronization context) and a test-only list in
  `tests/.editorconfig`. The check refuses any other `dotnet_diagnostic` line, `#pragma warning disable`,
  `SuppressMessage`, `#nullable disable` or `NoWarn`, except the two named, justified sites.
- Formatting: `dotnet format --verify-no-changes` in `make format`, driven by `.editorconfig`.

## Packages and supply chain

- **Central package management** (`Directory.Packages.props`): the only place a version is written;
  `CentralPackageTransitivePinningEnabled` pins a transitive dependency to the version of the same package listed in `Directory.Packages.props` (a transitive package that is NOT listed there floats to the lowest version satisfying its dependents, and is then frozen only by the lock file). The check
  refuses ranges, wildcards, prerelease versions, `Version=` and `VersionOverride=` on a reference.
- **Lock files** (`packages.lock.json` per project) with `RestorePackagesWithLockFile` and `RestoreLockedMode`
  set in `Directory.Build.props`: a restore that would change a resolved version or content hash fails. The
  check parses each lock file: contentHash on every entry, the direct set equals the project's references, and
  resolved equals the central version. `make relock` is the only target that unlocks.
- **Package source mapping** plus `<clear />`: one source (nuget.org over https), `*` mapped to it. This blocks
  dependency-confusion against any later private feed: a private prefix must be mapped explicitly.
- **Deterministic builds**: `Deterministic` and `ContinuousIntegrationBuild` true, so the same sources give
  the same binaries independent of checkout path.
- **Audit**: `NuGetAudit` (mode `all`, level `low`) turns any known advisory on a direct or transitive package into
  a build error under warnings-as-errors; only `NU1900` (the advisory feed was unreachable, e.g. an offline build)
  is exempt. `make audit` runs `dotnet list package --vulnerable --include-transitive` and fails closed if it
  prints no verdict.
- **Not built (stated, not hidden)**: SBOM generation (the lock files are the inventory; CycloneDX or
  Microsoft's `sbom-tool` is the next step), package signature verification beyond nuget.org's default,
  and a lock for the `dotnet-stryker` tool (the tools manifest pins an exact version, which has no content hash).

## Boundaries: the compiler first, tests second

Three projects are the three zones: `Svc.Core` references nothing and no package; `Svc.Orchestration` references
core only; `Svc.Shell` composes everything. A core file that names a shell type does not compile, because
the reference does not exist, which is stronger than a rule that something later must notice. NetArchTest or
ArchUnitNET would check naming conventions inside one assembly; with zones as assemblies they add a dependency
for nothing the compiler does not already say. What the compiler cannot say is kept as tests and checks:
`BoundaryTests` reads the referenced assemblies and the csproj files (so a reference added "temporarily" fails),
and the check script bans ambient I/O inside core and orchestration sources (`DateTime`, `Environment`, `File`,
`HttpClient`, `Random`, `Guid.NewGuid`, `async`). Reversal trigger: a zone grows internal layers that must not
reference each other; split the project further first, add NetArchTest only if a split is not worth it.

## Tests

- **xunit 2** with `Microsoft.NET.Test.Sdk` (VSTest). xunit v3 on Microsoft.Testing.Platform is the direction
  of travel; it is not the default here because Stryker.NET's integration and the `dotnet test` experience are
  proven on the VSTest path. Reversal trigger: Stryker.NET documents first-class MTP support.
- **Property tests with CsCheck**: shrinking, a plain C# API, no F# dependency (FsCheck's idioms are F#-first).
  The ledger laws (conservation, no negative balance, idempotence, replay equals state) are properties.
- **Mutation testing with Stryker.NET**, run per zone that holds decisions (core, orchestration), `break` threshold 75.
  Measured on the template: core 100 % (90.57 % before the null-guard and character-class edge tests were added),
  orchestration 84.00 % (survivors: tag and guard statements). The check refuses a configuration that lowers the threshold below 70
  or narrows `mutate`.
- **Real server in tests**: Kestrel on loopback port 0, real HttpClient; no TestServer, so the Kestrel limits, the
  shutdown sequence and the OpenTelemetry pipeline under test are the ones that ship.

## Telemetry and logging

- **OpenTelemetry .NET SDK**: `AddAspNetCoreInstrumentation` continues an incoming W3C `traceparent`; the use case
  starts `svc.deposit` / `svc.withdraw` spans from an `ActivitySource` and records metrics with `System.Diagnostics.Metrics`.
  Outbound `HttpClient` calls are instrumented too (`AddHttpClientInstrumentation`). OTLP export turns on with `SVC_OTLP_ENDPOINT`; unset means no export.
- **/metrics**: the Prometheus exporter package is still prerelease (`1.21.0-beta.1`) and the template allows no
  prerelease, so `/metrics` is a `MeterListener` renderer for the service's own meter (counters of any numeric type, up-down counters as gauges,
  observable instruments replaced not summed, histograms with `_bucket`/`le="+Inf"`/`_sum`/`_count`, HELP and TYPE lines, label escaping, no state
  cleared on render). It renders ONE meter (never the process-wide name), so two apps in one process cannot leak into each other. Reversal trigger: the exporter ships a stable version; replace `PrometheusText` with it.
- **Logging**: `ILogger` with the built-in JSON console formatter and **source-generated** `[LoggerMessage]` methods
  (`Platform/Log.cs`): no boxing, no formatting when the level is off, a fixed event id per message. CA1848 (use
  the generated delegates) is part of `latest-all`, so a plain `LogInformation` is a build error.

## Lifecycle

The generic host owns SIGTERM. `DrainOnStop` implements `IHostedLifecycleService.StoppingAsync`, which runs before
any hosted service (Kestrel included) is stopped: readiness flips to 503, the service waits `SHUTDOWN_DRAIN_MS`,
then Kestrel closes within `SHUTDOWN_TIMEOUT_MS`. A first version used `IHostedService.StopAsync` and the test
caught that Kestrel had already stopped listening, because the web server registers last and therefore stops first.

## Image

- Build stage: the SDK image by digest. Runtime: `mcr.microsoft.com/dotnet/aspnet:10.0-noble-chiseled` by digest (no
  shell, no package manager; about 52 MB), numeric non-root user 64198, `DOTNET_EnableDiagnostics=0` (the diagnostics
  IPC socket needs a writable /tmp, which a read-only root filesystem does not have).
- **Run it read-only**: `--read-only --cap-drop ALL --security-opt no-new-privileges`; nothing in the service writes to disk.
- **No shell, so no curl healthcheck**: the binary has a `--healthcheck` mode and `HEALTHCHECK` runs it.
- **Trimming and ReadyToRun are off.** Trimming breaks reflection-based minimal-API JSON binding and OpenTelemetry
  unless source generators and trim annotations are used throughout; ReadyToRun needs a runtime identifier and then a
  per-architecture image. Both reduce start time or size, neither is a correctness need. Reversal trigger: start-up
  time or image size is a measured SLO problem; then add `PublishReadyToRun` with a RID first, trimming last.
- **`InvariantGlobalization=true`**: the chiseled image carries no ICU. Culture-sensitive operations behave as the invariant
  culture (ordinal-like casing, no locale collation). Every wire value in this service is formatted with the invariant
  culture or is an ASCII identifier; a service that must sort or case user text by locale needs the `-extra` chiseled
  image (ICU) and `InvariantGlobalization=false`.

## Gates

`make check-fast`: preflight (the hermetic check), locked restore, format, build with warnings as errors, all tests.
`make verify`: check-fast, the boundary lane, mutation thresholds, vulnerable-package audit. Every recipe runs in the
SDK image by digest as the invoking user, `--cpus 2 --memory 3g --pids-limit 1024 --cap-drop ALL`;
`DOTNET_NETWORK=none` runs offline once the package cache is warm.

## Configuration is read in one place, really

`WebApplication.CreateSlimBuilder` binds environment variables and appsettings into the Kestrel and Logging sections by
itself. `ServiceConfig.Isolate` clears every configuration source right after the builder is created, so the endpoint and the
log level come only from `ServiceConfig` (the check allows `IConfiguration`, `GetEnvironmentVariable` and `.Configuration`
in that one file). The host-level `ASPNETCORE_*`/`DOTNET_*` settings read before the builder exists (for example
`ASPNETCORE_URLS`) are not covered: an explicit `Listen` makes Kestrel ignore `URLS`, which is what the image relies on.
`SHUTDOWN_DRAIN_MS` must be lower than `SHUTDOWN_TIMEOUT_MS` (validated at start).

## Infrastructure is pinned by content, not parsed

Five hand-written parsers (Makefile, Dockerfile, workflow YAML, shell, MSBuild) could each be walked around one
construct at a time. For the files nobody edits in a feature change the check now holds a sha256 per file and
fails on any difference; `make repin` recomputes the table and prints the diff. Reversal trigger: if a pinned file
changes weekly, move that file's variable parts out of it instead of loosening the pin. What stays parsed is what
developers edit daily: project files, package versions, lock files and sources.
