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

`make check-fast`: `make preflight` first (hermetic, no JDK, no docker: a few seconds; locks, pins, closed file
set, image, zones, test sources parsed), then the Gradle part: Spotless (google-java-format), Error Prone with
NullAway at error level, JUnit and jqwik tests, the architecture test, and finally the runner's XML totals
(tests > 0, no failure, error or skip) and the cited tests by name. The Gradle part is NOT a two-minute gate
cold: with an empty Gradle home it measured 579 s (dependency download, verification, compile); a warm home (cache filled,
images present) measured 153 s for the whole of `make check-fast` on a 2-CPU container, of which the preflight is
under a second. The next warm `make verify` (everything up to date in the Gradle home) took 91 s end to end:
the Gradle part of check-fast 33 s, PIT 33/33 mutants killed, SBOM, audit. Timings move a lot with cache state. Preflight alone is what to run in a tight loop.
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

## What protects the gates

Code-enforced: `gates/unit-check.sh` pins the infrastructure by sha256 and refuses any file outside a named class
(closed world, symlinks, undecodable files, ancestors with Gradle convention files). On a pull request the
workflow runs the check taken from the BASE ref (`gates/base-check.sh`, also the base's copy). The BASE's parser
splits both copies into exactly one pin table (strict row grammar, sorted, one `BEGIN`/`END` pair, anywhere else a
failure) and the rest; the rest must be byte-identical to the base's, so code, the `ORIGINS` table (which groups a
locked or declared artifact may come from; `--repin` never rewrites it) and the parser itself cannot change in a
PR that the base check vouches for. A PR that only moves pins gets them printed as annotations, and the PR's own
check holds the tree to the new table. A change to the rest needs a reviewer to merge past this check.
Not code-enforced, needs repository settings: CODEOWNERS on `gates/`, the workflow, `image.lock` and the pin
table with required reviews, so that re-pinning is not self-approving; and branch protection so the workflow
cannot be edited away in the same PR (a PR that edits the workflow itself runs its own edited workflow).

## How a test run is judged

`make check-fast` does not take the verdict from files the tests can write. Before Gradle runs, the gate and the set
of declared tests (`@Test`, `@ParameterizedTest`, `@Property`, `@ArchTest` in top-level classes, parsed from the
sources) are copied to a directory outside the unit. ORDER: the first Gradle invocation (`spotlessCheck
architectureTest`) compiles and runs ONLY the five pinned rule classes (`ArchitectureTest`, `CorePurity`,
`PurityNegativeTest`, `TestPurity`, `TestPurityTest`; `architectureTest` filters on their fully-qualified names and the
gate checks that list), so `TestPurity` judges the compiled test bytecode before any contributor test has executed;
its XML is copied into the snapshot directory. The second invocation (`test`) runs the contributor tests with the unit
mounted READ-ONLY (`IN_JDK_RO=1`: only `build/` and `.gradle/` are writable, so `src/`, `gates/`, the Makefile, Gradle
and lock files and `.github` reject writes with EROFS; Gradle refuses a project directory it cannot write, so `/work` itself is an empty
tmpfs and each top-level entry of the unit is mounted `:ro` inside it) and the Gradle home replaced by a throwaway copy (the cached
distribution, compiled build scripts and init scripts a test could poison are never the real ones); its XML is copied
out too. The verdict (`--test-reports --results`) reads only those copies. It requires exactly the declared set (class and
method), nothing skipped, aborted, failed, extra or missing (a test disabled at run time by an extension is a
skipped testcase: RED), and every test `production.yaml` cites. Then a CANARY: the unit is copied outside the tree,
the gate checks the copy still passes its own rules, one fixed edit is applied to `core/Ledger.java` (a deposit
subtracts), and `gradlew test` on the copy (also read-only, throwaway home) must FAIL with at least one failed test;
a suite that stays green cannot fail ("the test run cannot fail"). The canary costs one more compile and test run
(see timings). A test that rewrites its own source after the purity invocation cannot: the tree is read-only.
Main code is held too: no file write, process spawn or `System.exit` in `service..` main classes, and
`Runtime.halt` only in the pinned `Main` (a test could otherwise call a helper there); `TestPurityTest` evaluates this
on the real main classes and on planted fixtures, and the text rule `main-purity` is its early gate.
Test classes are held to an ArchUnit allowlist over BYTECODE (`TestPurity`) that names TYPES, not packages: the
unit's own packages, a short list of JUnit and jqwik types (`Test`, `Assertions`, `Property`, `ForAll`, ...), pure
value packages (`java.time`, `java.math`, `java.util.regex|function|stream|concurrent`), a few `java.io`, `java.net`
and `java.nio.file` types by name (`Path` and `Files`; no `File*`, `URL`, `FileChannel`, `Scanner`, `Formatter`,
`ServiceLoader`, `java.util.logging`), and nothing from `org.junit.jupiter.api.extension`, `TestFactory`, `Tag`, or
the `condition` annotations, so no extension, condition or factory can disable or rewrite a test at run time. Call
rules cover what an allowed type can still do: no `System.exit` (also as a method reference), `Runtime`, reflection,
method handles, processes, file writes (`Files`, `PrintWriter(path)`, file body handlers), `opentest4j` aborts or
`Assumptions`; only the observability test, by fully-qualified name, reads a file. No class is exempt by package:
the five rule classes in `service.architecture` that must use ArchUnit's own API are exempt by name (and are pinned
files), so a new class there is held to the same allowlist. The text rule in the check is only the early gate. The
JDK's Security Manager is gone, so nothing stops a test from calling `System.exit`: it is caught because the
executed set no longer equals the declared one.
What a test can still write, in container mode (the default): `build/`, `.gradle/` and `/tmp` inside the container, and
the throwaway Gradle home copy; nothing else in the unit, and nothing on the host. It cannot reach the host: the
snapshot directory (gate copy, expected set, copied reports), the canary copy and the verdict step live on the host
side of the container boundary. Forging a report adds an undeclared test (RED) or changes nothing the verdict reads,
hiding a test removes a declared one (RED), and a suite that cannot fail is RED at the canary. Threat model, said
plainly: the canary only catches a suite that cannot fail BY MISTAKE (hollow, or tests that never reach the core). A
test that detects it is running on the patched copy (reads the core source or class, a process-wide property, `/proc`,
the JVM beans) and behaves honestly only there can pass the canary; what stops it is the allowlist over test bytecode,
each rule with a planted fixture, judged BEFORE any contributor test runs. What remains: arbitrary Java that fits the
allowlist (pure computation, the unit's own code) and writes under `build/`; string literals such as `/proc` are invisible
to bytecode rules and only the missing APIs keep them harmless; a hostile `src/main` change is a code-review matter
(the main-purity rules and the pinned files are the tripwires, not a sandbox).
Native mode (`JAVA_NATIVE=1`) has no such boundary (no container, so no read-only mount and no throwaway Gradle home: the
tests run as the gate's user and own the snapshot directory), so it is ADVISORY: it prints that the result does not count and `make check-fast` exits non-zero under
`CI=true`. Measured warm, the Gradle part took 22 s and the canary 22 s (`make check-fast` 47 s end to end; the
second Gradle invocation adds a JVM start of a few seconds).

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
