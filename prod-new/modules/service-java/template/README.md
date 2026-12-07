# <SERVICE>

A Java 25 (LTS) service born at the standard: three zones, tracing and metrics from the first commit,
health and readiness, config from the environment in one place, graceful shutdown, a digest-pinned
non-root image.

## Zones

| Zone | Package | May import | Holds |
|------|---------|------------|-------|
| core | `service.core` | the JDK value types and `org.jspecify` | the pure ledger rules, no I/O |
| orchestration | `service.orchestration` | core, and its own ports | the single writer, the `EventStore` and `Telemetry` ports |
| shell | `service.shell` | everything | HTTP, config, logs, OpenTelemetry, Micrometer, `Main` |

`ArchitectureTest` (ArchUnit) fails the build when core reaches the shell, when orchestration names a
vendor client, or when anything but `Config` reads the environment.

## Configuration (`Config`, the only reader of the environment)

`SVC_HOST` (default `127.0.0.1`), `SVC_PORT` (8080), `SVC_REVISION` (`dev`), `SVC_DRAIN_MILLIS` (2000),
`OTEL_EXPORTER_OTLP_ENDPOINT` (unset: spans are created and propagated but not exported).

## Surface

`GET /healthz`, `GET /readyz` (503 while draining), `GET /metrics` (Prometheus text), `GET /balance`,
`POST /deposit?id=&amount=`, `POST /withdraw?id=&amount=`. A W3C `traceparent` is continued and returned.

## Gates

`make check-fast`: hermetic preflight (locks, pins, image, zones parsed), Spotless (google-java-format),
Error Prone with NullAway at error level, JUnit and jqwik tests, the architecture test.
`make verify`: check-fast, PIT mutation threshold (core and orchestration), CycloneDX SBOM, osv-scanner audit.
Not gated: line coverage, load, the network edge.

## Dependencies, locks, offline

Versions are exact in `gradle/libs.versions.toml`. `gradle.lockfile` (and the buildscript and settings
lockfiles) lock every resolved configuration; `gradle/verification-metadata.xml` carries a SHA-256 for every
artifact and plugin. `make lock-write` is the only way they change. With the dependency cache filled once,
`make offline-test` runs the whole check under `--network none`. The wrapper distribution and jar are pinned
by checksum (`gradle-wrapper.properties`, `image.lock`).

## Image

`make image` builds the two-stage image: pinned JDK builds, pinned distroless Java runs as `nonroot`, with
`-XX:MaxRAMPercentage=75 -XX:+ExitOnOutOfMemoryError`. Run it with `--read-only`; there is no shell in it.

## Changing the unit

Infrastructure files are PINNED by sha256 inside `gates/unit-check.sh` (rule `pinned-infrastructure`):
`Makefile`, `unit.mk`, `Dockerfile`, `gates/in-jdk.sh`, the workflow, `settings.gradle.kts`, `gradle.properties`,
the wrapper files, `image.lock`, and `build.gradle.kts` apart from its `dependencies { }` block. They are
not edited day to day; when one must change, change it AND re-pin in the same change:

    gates/unit-check.sh --repin      # rewrites the pin table inside the check, nothing else

(in the module tree the same flag is on `scripts/service-java-check.sh`; it also refreshes the shipped copy).

- Add a dependency: add the line to `gradle/libs.versions.toml` (exact version), reference it as
  `libs.<alias>` in the `dependencies { }` block of `build.gradle.kts` (only `implementation`,
  `testImplementation`, `testRuntimeOnly`, `errorprone` lines of that shape are accepted), then
  `make lock-write` (network; cold cache ~10 minutes, it rewrites `gradle.lockfile`,
  `settings-gradle.lockfile`, `buildscript-gradle.lockfile` and `gradle/verification-metadata.xml`; review that diff).
- Add a source file: put it under `src/main/java/service/<core|orchestration|shell>/` or `src/test/java/service/`,
  then `make fmt`. A new top-level package or a `generated` directory is refused; a test needs a line in
  `production.yaml` only when it verifies a declared clause.
- Add an environment variable: add it to `shell/Config.java` (the only reader), document it above, add a test.
- Add a module/subproject: not supported by this template (`build-files` refuses `include(...)`); start a new unit.
- Bump the JDK or a base image: edit `image.lock` (digests), re-pin, and rerun `make verify`.
