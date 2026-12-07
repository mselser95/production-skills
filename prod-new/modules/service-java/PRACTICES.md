# Practices: the Java service template (service-java)

Research notes behind the choices in `template/`, checked on 2026-12-07 against the vendors' own
release listings and the Maven Central / Gradle Plugin Portal metadata. Each choice states what would
reverse it.

## JDK: 25 (LTS)

- JDK 25 is the current long-term-support release (GA 2025-09; the next LTS is 29, due 2027-09). The
  six-month releases in between (26, 27, 28) are not supported past their successor and are not used.
- Support window: Adoptium lists Temurin 25 as supported "at least" until 2031-09 on older copies of its
  support table and 2033-09 on the current page; no fixed end date is published for an LTS. The template
  plans against the earlier date. Oracle's own free-terms window is shorter, which is why the image is Temurin.
- The pinned build image is `eclipse-temurin:25-jdk` by manifest digest (25.0.5.1 at pin time); the runtime
  is distroless Java 25. Both digests live in `image.lock`, and a bump is a reviewed change.
- Reversal: move to the next LTS when it has had two quarterly updates and Error Prone, PIT and ArchUnit
  all declare support for its class-file version.

## Build tool: Gradle (Kotlin DSL) 9.9.3, not Maven

Chosen because the three supply-chain controls are native to it and need no extra plugin:

1. Dependency locking: `dependencyLocking { lockAllConfigurations() }` writes `gradle.lockfile` with the
   exact resolved version of every configuration; a resolution that differs from the lock fails.
2. Verification metadata: `gradle/verification-metadata.xml` holds a SHA-256 for every artifact and plugin
   the build resolves; an artifact whose bytes changed fails the build before it is used.
3. Wrapper pinned by checksum: `distributionSha256Sum` pins the Gradle distribution; the wrapper jar
   is pinned by the checksum Gradle publishes, held in `image.lock` and compared by the preflight.

Maven has no lockfile of its own; the usual substitute (enforcer plus a dependency-lock plugin plus the
checksum extension) is three third-party moving parts for what Gradle ships. Maven's convention-first
build is simpler to read, which is its real advantage; it does not outweigh the lock.

Reproducibility: versions are exact in `gradle/libs.versions.toml` (a catalog, parsed by the preflight),
the toolchain is pinned to 25, the JDK image is pinned by digest, and `gradle.properties` turns the daemon,
build cache and parallelism off so a gate run is one process tree. Archive reproducibility (stable file
order, no timestamps) is on by default in Gradle's archive tasks only when configured; the template builds a
`lib/` directory of jars, not an archive it signs, so bit-for-bit archives are NOT claimed.

Offline / CI path: the dependency cache lives in a Gradle home that the gate wrapper mounts
(`.gradle-home/`). `make lock-write` (network) is the only step that changes locks and checksums. After the
cache is filled once from those, `make offline-test` runs format, compile, tests and the architecture test with
`docker --network none` and `gradle --offline`; if any artifact is missing from the cache it fails, which is
the point. A CI job restores the same directory from a cache keyed by the hash of the lockfile.

Reversal: choose Maven only if an organisation standard forces it; then pair it with the enforcer rules
`dependencyConvergence` and `requireUpperBoundDeps`, the `checksum-maven-plugin`, and a wrapper pinned with
`distributionSha256Sum` and `wrapperSha256Sum`.

## HTTP stack: the JDK's built-in server, no framework

- `com.sun.net.httpserver` (module `jdk.httpserver`) with a virtual-thread-per-task executor. Zero
  dependencies, so no framework vulnerability class and no annotation scanning; five routes fit in one class.
- What it lacks: TLS termination tuning, HTTP/2, a router, request-size limits (the template bounds the query
  itself and takes no body), and graceful per-connection draining beyond `stop(delay)`.
- Reversal trigger: more than about ten routes, a body parser with schema validation, HTTP/2, or mutual TLS
  in the process. Then move the shell (only the shell) to a mainstream choice: Javalin or Helidon SE for a
  thin layer, Spring Boot only when the team already runs it. The zones make this a shell-only change, and the
  architecture test keeps the framework out of core and orchestration.

## Virtual threads and structured concurrency in JDK 25

- Virtual threads are final since JDK 21. JDK 24 removed the main pinning-on-`synchronized` problem, so
  `synchronized` in `LedgerService` does not pin a carrier thread for the lock itself.
- Structured concurrency (`StructuredTaskScope`) is still a preview API in JDK 25 (fifth preview, with a
  reshaped API). The template does NOT use it: a preview API needs `--enable-preview` at compile and run time
  and its class files are tied to one JDK. Use it only after it is final, or behind a thin port.
- Scoped values are final in JDK 25 and are an option for request-scoped data; the template carries trace
  context with the OpenTelemetry `Context` instead.

## Observability: OpenTelemetry SDK (library, not the agent) plus Micrometer

- Traces: the OpenTelemetry Java API and SDK, configured in code in `Observability`. The Java agent is not
  used because it rewrites bytecode at start, adds a second dependency set that no lockfile of the service
  covers, and hides what the service emits from its own tests. The span names and attributes are an explicit,
  tested contract (`observability/spans.yaml`). W3C trace context is extracted from the request and
  injected into the response; OTLP export turns on only when `OTEL_EXPORTER_OTLP_ENDPOINT` is set.
- Metrics: Micrometer with the Prometheus registry. It gives text exposition with no extra server and the
  same series names the other service templates use (`svc_*`). OpenTelemetry metrics through the Prometheus
  exporter was weighed: that exporter is still alpha and starts its own HTTP server, which this service
  does not want. Reversal: switch when the exporter is stable and shares the JDK server.
- Logs: one JSON object per line on stdout from a 40-line writer, no logging framework. Reversal: a real
  logging stack when a library the service adds needs SLF4J bindings.

## Static analysis and format

- Error Prone with NullAway: NullAway raised to error level over package `service`, JSpecify mode, and
  `@NullMarked` on every zone package. `-Xlint:all -Werror` makes every javac warning a failure. Error Prone
  on a modern JDK needs the `--add-exports/--add-opens` list the build puts in `gradle.properties`.
- Formatting: Spotless with google-java-format; `spotlessCheck` is part of `check-fast`, `spotlessApply`
  (`make fmt`) fixes.
- Architecture: ArchUnit tests in `service.architecture` encode the zones (core imports no shell and no
  orchestration, only JDK value types; orchestration names no vendor client; only `Config` reads the
  environment). The hermetic preflight checks the same boundaries on the source text, so a deleted or
  neutered architecture test is itself a failure.

## Tests

- JUnit Jupiter 6 on the JUnit Platform, with jqwik for properties (conservation, idempotency, replay).
  The brief said JUnit 5; JUnit 6 is the current line and keeps the same annotations.
- PIT (pitest-gradle-plugin) with the `STRONGER` mutators on `service.core` and `service.orchestration`,
  `mutationThreshold = 85`. The shell is excluded from mutation on purpose: I/O wiring is covered by the
  in-process HTTP tests, and mutating socket code yields equivalent-mutant noise.

## Supply chain

- Lock + checksums + pinned wrapper (above). Plugins are resolved from the Plugin Portal and Central only,
  and verification metadata covers plugin artifacts too. No `mavenLocal`, no http repositories, no
  dynamic versions: the preflight parses and refuses each.
- SBOM: the CycloneDX Gradle plugin (`make sbom`) writes a CycloneDX document from the resolved graph.
- Vulnerability scan: `osv-scanner` reads `gradle.lockfile` (`make audit`, network, fails closed).
- Signature verification (PGP) is off: checksums catch a changed artifact, not a first-time malicious one;
  reversal trigger is the registry offering signed provenance for the dependencies in the catalog.

## Container image

- Build stage: the pinned JDK image runs `./gradlew installDist`; runtime stage: pinned distroless
  Java 25 (`nonroot` user, no shell, no package manager). A jlink-built minimal runtime was weighed: smaller
  by about 100 MB but a second thing to patch; distroless gives the JRE patches through the digest bump.
- JVM flags: `-XX:MaxRAMPercentage=75` (heap follows the cgroup limit), `-XX:+ExitOnOutOfMemoryError` (a
  clean exit the orchestrator restarts, not a zombie), `-XX:+UseSerialGC` (small containers; switch to G1 at
  two or more CPUs of limit). Run with `--read-only`; the service writes nothing to disk.
- No HEALTHCHECK instruction: distroless has no shell or curl. Liveness and readiness are the `/healthz` and
  `/readyz` routes, probed by the orchestrator.

## Second pass: pinned infrastructure, environment, shutdown, signatures, timings

- Infrastructure is pinned by content, not parsed. `Makefile`, `unit.mk`, `Dockerfile`, `gates/in-jdk.sh`, the
  workflow, `settings.gradle.kts`, `gradle.properties`, the wrapper files (`gradlew`, `gradlew.bat`, jar and
  properties), `image.lock`, the ignore/editor files and `build.gradle.kts` (without its `dependencies { }` block)
  carry a sha256 in a table inside the check (`# BEGIN PINS`). The service name is normalised to the slot token before
  hashing, so a unit assembled under another name passes its own gate (proved in both layouts). Hand parsers of
  Makefile, Dockerfile and YAML are bypassable construct by construct (target-specific variables, `; exit 0`,
  `shell:` overrides, flow-style steps), so they stay only as a second line, never as the control. Re-pin with
  `gates/unit-check.sh --repin` in the same change. Parsers remain for what developers edit: the catalog, the
  dependencies block (a closed line grammar), the lock and verification files, and the sources.
- Environment is configuration. `gates/in-jdk.sh` forwards nothing from the caller into the container except
  `HOME` and `GRADLE_USER_HOME`; the native (CI) path runs under `env -i` with a five-name allowlist; a Gradle home
  that holds a `gradle.properties` or an init script is refused (a poisoned cache is configuration).
- Signatures. `verify-signatures` is false: Gradle verifies SHA-256 checksums only. A checksum proves the bytes equal
  the ones recorded when the metadata was written; it does not prove who produced them, so the first recording is a
  trust-on-first-use step and a compromised artifact recorded at that moment is accepted. Turning signatures on needs
  the dependencies' PGP keys in `gradle/verification-keyring.keys` (`--write-verification-metadata pgp,sha256
  --export-keys`), a reviewed key list, and an `ignored-keys` policy for artifacts that publish none; many artifacts
  do not publish signatures, so the realistic step is per-group `trusted-key` entries for the groups that do.
- Plugins are covered. `buildscript { configurations.classpath { activateDependencyLocking() } }` makes Gradle write
  `buildscript-gradle.lockfile` for the plugin classpath, and every plugin artifact is in the verification metadata
  (checked cold: a fresh Gradle home resolves with verification on).
- Shutdown: SIGTERM runs the hook: readiness drops, the drain waits, in-flight requests complete, the listener closes,
  telemetry flushes, and the process exits 0 (a JVM otherwise exits 143 = 128+15 after SIGTERM, which an orchestrator
  reads as a crash; `Runtime.halt(0)` after a completed drain, `halt(1)` when the drain failed). `SVC_DRAIN_MILLIS` must
  be shorter than `SVC_SHUTDOWN_MILLIS` (config refuses otherwise). `ShutdownTest` holds a request across shutdown.
- Timings measured on the development laptop (Docker Desktop, 2 CPUs, bind-mounted work dir), not on CI: cold Gradle
  home, `lock-write` 597 s and first `fmt` 512 s; cold `check-fast` 579 s. Warm (cache filled): `make test` 165 s,
  `make architecture` 123 s, `make mutation` 27 s; roughly 100 s of each is fixed Gradle script compilation and
  daemonless startup in this environment, not the tests (the tests themselves total about a minute). The two-minute
  rule is NOT met by a cold run and only approached by a warm one here. CI is warm by construction: the Gradle home is
  cached keyed by the content of the lockfiles, the verification metadata and the wrapper properties, with a
  prefix restore key; a prefetch image (`docker build` of the Dockerfile's build stage, which resolves every locked
  dependency into a layer) is the next step if the cold path matters, and is not built here.
