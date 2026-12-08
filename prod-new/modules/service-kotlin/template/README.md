# <SERVICE>

A Kotlin (JVM, Java 25 bytecode) service born at the standard: three zones, tracing and metrics from the first
commit, health and readiness, config from the environment in one place, graceful shutdown, a digest-pinned non-root
image. It is the Kotlin sibling of `service-java`: same build image, same gates, same verdict plumbing, so the two stay
comparable. Only what differs is described in depth here.

## Zones

| Zone | Package | May import | Holds |
|------|---------|------------|-------|
| core | `service.core` | `kotlin.collections`, `java.lang`/`java.util`/`java.time` value types | the pure ledger rules (a balance and a decision, no collection, no I/O) |
| orchestration | `service.orchestration` | core, and its own ports | the single writer, the bounded idempotency window (`SeenWindow`), the `EventStore` and `Telemetry` ports |
| shell | `service.shell` | everything | HTTP, config, logs, OpenTelemetry, Micrometer, `main` |

`ArchitectureTest` (ArchUnit, over bytecode) fails the build when core reaches the shell, when orchestration names a
vendor client, or when anything but `Config` reads the environment. One package per file, equal to its directory (a
`.kt` file may declare any `package`; the check refuses a mismatch). No `.java` and no `.kts` source exists in the
unit: a stray one fails the closed-world rule.

## Configuration (`Config`, the only reader of the environment)

`SVC_HOST` (default `127.0.0.1`), `SVC_PORT` (8080), `SVC_REVISION` (`dev`), `SVC_DRAIN_MILLIS` (2000),
`SVC_SHUTDOWN_MILLIS` (10000), `SVC_IDEMPOTENCY_WINDOW` (100000, 1 to 1000000), `OTEL_EXPORTER_OTLP_ENDPOINT` (unset: spans are created and propagated but not exported).

## Idempotency window

A re-delivered event id is answered `duplicate` and not applied, but only while the id is inside the window: the ids of
the last `SVC_IDEMPOTENCY_WINDOW` APPLIED events (default 100000; memory is one set entry plus one queue entry per id: about 200 to 300 bytes for an id of the maximum 64 characters, so the cap of 1000000 is about 200 to 300 MB of heap, estimated, not measured; the JVM's default heap is a quarter of the container memory, so size the window and the memory together). When the window is full
the oldest id is forgotten, so **a retry older than the window is treated as a new event and applied again**. Size the
window above your clients' maximum retry horizon, counted in applied events (events per horizon, not seconds). Why a
count and not a time window: the memory bound is exact and needs no clock in the service. Why the index is not in the
core: a core value that carried the set would copy it on every applied event (quadratic in the number of events) and
could never forget an id; the core only receives `alreadySeen` as an argument (`ArchitectureTest` and `CorePurity` refuse
any `Collection` or `Map` field in core; arrays and sequences are not checked, and a value that needs a fixed list of items changes the rule in a reviewed change). The duplicate check, the journal append and the index update run under one lock;
`LedgerService.recover(journal)` rebuilds balance and window from the journal, which is the source of truth, so a crash
between the append and the index update cannot apply an event twice on replay. Recovery replays EVERY journal entry as
applied and never consults the window (only admitted events are journaled, and an id may be in the journal twice: it left
the live window between its two applications); an id journaled twice sits where its LAST application was (`SeenWindow.moveToBack`;
the live `add` is unchanged). An entry the core refuses (an invalid event, or one the balance cannot take) is a corrupt
journal: `recover` throws `IllegalStateException` naming the entry index and id (never an amount), publishes nothing, and the
service then refuses `apply` and `balance` instead of serving a partial ledger. The service FAILS CLOSED: `apply` and `balance`
are refused (`NotServingException`, HTTP 503 with the body `unavailable`, no detail) unless recovery has SUCCEEDED, so an unrecovered
service (recovery not yet finished, never called, or failed) never serves from an empty ledger and an empty window; the refusal is
decided before the lock, so a command sent while recovery runs is answered at once. `recover` runs ONCE, on a fresh service: a second
call throws BEFORE touching anything (a recovered service stays recovered and serving, a failed one stays failed), and a failure INSIDE the
fold (corrupt entry, failing counter or iterator) leaves the service not serving for good. `build` runs `recover(store.entries())` BEFORE `HttpApi.start()` (the listener never accepts a command first). `GET /readyz`
is 503 `recovering` until `recover` has succeeded and 503 `recovery failed` after a failed one. After a failed recovery the process
STAYS ALIVE, not ready: `/healthz` stays 200, every command and balance read is 503 and the log carries the entry's index and id (a
restart cannot repair a corrupt journal, so exiting would only crash-loop); this differs from the Java sibling, which exits non-zero. The template's in-memory journal (`MemoryStore`) is
process-lifetime only AND unbounded: it grows by one event per applied command and is never trimmed, so it is a stand-in for tests and demos, not a store; a durable `EventStore` adapter must supply the journal `build` recovers from. When the journal append throws, the state is unchanged, the failure is counted as `svc_commands_total{outcome="failed"}` for that command, and the exception propagates.

## Surface

`GET /healthz`, `GET /readyz` (503 until recovery has succeeded, and while draining), `GET /metrics` (Prometheus text), `GET /balance`,
`POST /deposit?id=&amount=`, `POST /withdraw?id=&amount=`. A W3C `traceparent` is continued and returned.

## Alert rules

Alert rules (promtool-tested, pinned in `observability/image.lock`): `observability/alerts/kotlin.rules.yml` with its tests in `kotlin.rules.test.yml`; one runbook section per alert in `observability/RUNBOOK.md`.
The set is the same in every service template, so one dashboard or alert file serves them all; thresholds are conventions, tune them per service. Run the tests (the pin is `observability/image.lock`):

`docker run --rm --network none -v "$PWD/observability/alerts:/t:ro" --entrypoint promtool quay.io/prometheus/prometheus:v3.16.0@sha256:9332054523223e2ddc18d8101799d54a4a8d823b030c53216f063a6c117773cd test rules /t/kotlin.rules.test.yml`

Required metrics (the series the rules select; each is in `observability/emitted-metrics.yaml` and exported by this template):

- `svc_build_info`
- `svc_commands_total`
- `svc_ready`
- `svc_recovery_failed`

| Alert | Series | Severity |
|-------|--------|----------|
| SvcMetricsAbsent | `svc_build_info` | page |
| SvcNotReady | `svc_ready` | warning |
| SvcRecoveryFailed | `svc_recovery_failed` | page |
| SvcJournalAppendFailing | `svc_commands_total` | page |
| SvcCommandsRejectedRatioHigh | `svc_commands_total` | warning |
| SvcCommandsInvalidRatioHigh | `svc_commands_total` | warning |

No latency alert: the template exports no histogram or summary, and none is invented here. No restart or crash-loop alert: the runtime exposes no process start-time series (the exposition carries no JVM or process series); a crash loop shows as restarts in your orchestrator and as `SvcMetricsAbsent` flapping.
No duplicate-ratio alert: a re-delivered id is the idempotency contract working. No idempotency-window alert: the window is a count, and no metric reports its fill.


## Kotlin decisions, with their reasons

- **Null safety at the boundary.** Kotlin types are null-safe, but everything the JDK returns is a platform type
  (`String!`) that the compiler lets through unchecked. `-Xjsr305=strict` and `-Xjspecify-annotations=strict` turn a
  Java nullability annotation into a Kotlin type; for the rest, every value that enters from Java (`System.getenv`,
  `HttpExchange` getters, request headers) is wrapped on the line that receives it (`.orEmpty()`, `?: default`,
  `toLongOrNull()`), so a platform type never travels further. `Config.from` takes a `Map<String, String>`, and
  `ConfigTest` pins the absent-variable path. `!!`, `lateinit`, `TODO()` and an unchecked `as` are refused in core and
  orchestration (rule `zones`).
- **Coroutines: none in the template.** The core is synchronous and the HTTP server runs one virtual thread per
  request, so a coroutine would add the failure modes (a swallowed `CancellationException`, `GlobalScope`, a blocking
  call on `Dispatchers.Default`) without a benefit. The check refuses `GlobalScope`, `runBlocking` and
  `kotlinx.coroutines` in main code. A service that adopts them follows the rules in `PRACTICES.md`: structured
  concurrency (a scope cancelled and joined in shutdown), cancellation propagates (rethrow `CancellationException`),
  blocking calls on one named bounded dispatcher, the OpenTelemetry context carried explicitly across `launch`.
- **`kotlinx.serialization` over reflection, when a service needs JSON.** It is generated at compile time, so the rule
  "no reflection by name" stays true; a reflective mapper needs `kotlin-reflect`, which the check refuses in the
  catalog. The template has no JSON, so it ships neither.
- **Lint gate: ktlint (through Spotless) and the compiler, not detekt.** `allWarningsAsErrors` and `extraWarnings` make
  every warning a failure; ktlint formats and lints; detekt 2.x was still alpha for Kotlin 2.4 when this was written.
- **Explicit API mode is off.** It protects the public surface of a library. This is an application: its public
  surface is its HTTP routes.
- **Purity is judged on bytecode.** Kotlin hides calls the source never imports (`println` is `System.out`,
  `exitProcess` is `System.exit`, a top-level function is a `FooKt` class, `x as y` renames an import), so the
  allowlists (`CorePurity`, `TestPurity`) read the class files; the text rules of the check are only the early gate.

## Gates

`make check-fast`: `make preflight` first (hermetic, no JDK, no docker: seconds; locks, pins, closed file set, image,
zones, sources parsed), then the Gradle part: Spotless (ktlint), the Kotlin compile with warnings as errors, JUnit and
jqwik tests, the architecture test, and finally the runner's XML totals (tests > 0, no failure, error or skip) and the
cited tests by name. `make verify`: check-fast, the CycloneDX SBOM, the osv-scanner audit. Not gated: line coverage,
mutation score, load, the network edge.

**Measured timings** (this module's first run, a 2-CPU Linux container, `docker run` as the gates do; the host was a
shared Mac running other containers, so read them as one sample, not a distribution):
Each number says which tree it was measured on. "Pre-PR tree" = master 71afc91f plus the uncommitted module (before commit 47c38b52); "fix tree" = 47c38b52 plus the idempotency-window change and the trap fix (uncommitted when measured).
- Pre-PR tree, `make deps` (online, empty Gradle home, wrapper distribution downloaded too): 106 s.
- Recovery pass (restart tests and the recovery fixes; scratch copy with the slots filled, Gradle offline in the pinned JDK container): 12 architecture and 30 contributor tests before, 12 and 40 after, 0 failures, skips or errors. Fail-closed pass (the hole: before recovery, `apply` and `balance` served from an empty ledger): 12 and 40 before, 12 and 46 after, with one more test pinning that a second `recover` leaves a healthy or failed service as it was (3 tests, 2 jqwik properties ported from `service-java`: the window rebuilt with the live size equals the live one in order, and with a larger window it holds the last N distinct ids by last occurrence).
- Pre-PR tree, `make check-fast` right after it (network off for both Gradle invocations, dependency cache read-only): 92 s, canary run 20 s; 12 architecture and 21 contributor tests, 0 failures.
- Pre-PR tree, a second `make check-fast` on the filled cache: it FAILED after 72 s, on the cleanup error described below (the tests had passed).
- Pre-PR tree, the same run repeated after the first trap fix: green, but 482 s wall time, because the host load average was about 125 (other agents' containers): a load-sensitivity sample, not the gate's cost.
- Fix tree, `make check-fast` on a filled cache (network off): 54 s, canary 10 s; 12 architecture and 28 contributor tests, 0 failures. One sample on a shared host.
- Second-pass tree (the working tree of branch b39/kotlin-pass2, rendered with the service name `app`; the JDK image of `image.lock`, as `gates/in-jdk.sh` runs it; the host load average, shown per line, came from other agents' containers). The `make` targets were NOT invoked as such: their host-side check steps (`python3 -I`) were run in the CI image instead, and the Gradle steps through `gates/in-jdk.sh` with the Makefile's own arguments.
  - `make deps` equivalent (online, Gradle home created in that run): 42 s, load 5 to 11 (the first attempt stopped at `spotlessCheck` after 41 s because a new test was not ktlint-formatted: the formatter works).
  - `make check-fast` equivalent on that filled cache, network off for both Gradle invocations: preflight and snapshot 11 s, architecture Gradle 18 s, test Gradle 39 s, verdict 1 s, 69 s in all, load 12 to 18; 12 architecture and 29 contributor tests, 0 failures, skips or errors. The CANARY step was not run (it drives docker from the check, which may not run on the host in that setup).
  - Mutation proof of the new tests: with the window cap put back to 10000000 and the `commandFailed` call removed, `ConfigTest.theIdempotencyWindowHasADefaultAndABound`, `LedgerServiceTest.aFailingJournalLeavesTheStateUnchanged` and `ObservabilityContractTest.aJournalFailureIsCountedAsAFailedCommandAndNothingElse` went red; restored, green.
  - `make offline-test` equivalent (`build/` and `.gradle/` removed, Gradle home filled by the step above, `--network none`): BUILD SUCCESSFUL in 24 s, load 56 to 42 (the load inflates it).
  - `make sbom` equivalent: 16 s, BUILD SUCCESSFUL, `build/reports/cyclonedx/bom.json` written.
- Audit-fix pass (tree: master 5b674975 plus this change; host load average 35 to 119 from other agents' containers, so every time below is inflated; the `make` targets were not invoked as such, their steps were run through the same wrappers, host-side python in the CI image):
  - Before: `make audit` equivalent FAILED (rc 1, 2 s): `com.google.guava:guava 33.7.1-jre` in `buildscript-gradle.lockfile`, GHSA-xxph-c9ww-hj94, CVSS 8.2, fixed in 33.7.2. Path: `org.cyclonedx.bom` plugin 3.6.1 (its latest release) -> `cyclonedx-gradle-plugin` -> `maven-core` 3.10.0 -> guava 33.7.1. No plugin release brings a fixed guava, so `build.gradle.kts` forces the build classpath to 33.7.2-jre (same minor line, patch release); drop that block when a plugin release does.
  - After: `make lock-write` equivalent (online) changed one lock line and added the 33.7.2-jre checksums; locks are byte-identical when re-written with the final build file. `make audit` equivalent: rc 0, "No issues found", 2 s, over both locks it scans (`settings-gradle.lockfile` holds no packages and the scanner cannot parse it). `make check-fast` equivalent on a filled cache, network off: preflight ok, architecture Gradle 2 m 34 s, test Gradle 2 m 36 s, verdict ok; 12 architecture and 30 contributor tests, 0 failures. `sbom` equivalent: 46 s, rc 0. The canary step was not run.
  - `LedgerService`: a `commandFailed` that throws no longer hides the journal's exception (it is attached with `addSuppressed`); with the old catch put back, `aFailingCounterDoesNotHideTheJournalFailure` is the one test that goes red.
  - Known-bad list (rule `lock-reach`): 6 selftest cases (measured: 401 before, 407 with them); the metadata extension below adds 4 more. The neuter script was cut at 110 s in both phases at load 35 to 119 (rules phase: 39 killed, 0 survived before the cut; mutants phase: 8 killed); not completed in this pass.
  - The neuter script, in its two halves (`NEUTER_PHASE=rules`, `NEUTER_PHASE=mutants`; the whole run is longer than 110 s on a loaded machine): rules 45 of 45 killed, 0 survived (50 s, load 8); check mutants 9 of 9 and wrapper mutants 6 of 6 killed (73 s, load 8). It proves that with one rule's reports dropped from a copy of the check, that rule's selftest cases go green-instead-of-red, and that each listed weakening of the shipped wrapper or of one clause is caught.
  - Known-bad list, metadata extension: a listed version that the verification metadata still trusts as a component is refused too (Gradle keeps old entries when it rewrites the metadata incrementally). The metadata was rewritten from an empty `<components>` with a cold Gradle home through the `lock-write` command line (online): the diff removes only `guava 33.7.1-jre` (jar, module) and `guava-parent 33.7.1-jre` (pom), adds nothing, the three lockfiles are byte-identical. Selftest 410 ok, 0 failed (3 new cases: two RED, one green control), 95 s at load 21 in the CI image. `make check-fast` equivalent on a cold-filled cache with verification on, network off: 12 architecture and 30 unit tests, spotless 30 s, tests 19 s; SBOM 11 s.
- The module selftest (401 cases on the previous tree, 411 with the known-bad cases; CI image, `--cpus 2`), alone on one machine whose load average was 5 to 37 (other agents' containers): before the pool (16 cases at a time) 61, 62, 96 and 107 s; through the job pool (`SELFTEST_JOBS`, default `nproc` capped at 4) 41, 50, 56 and 60 s at width 3 or 4, and 109 s once at load 36 and above. At width 1 the whole suite took longer than 110 s at load 15 and finished under it once at lower load. One sample set, not a distribution.
- Tool classpaths in the audit: `make audit` covers more than the locks: tool classpaths that dependency locking cannot reach (the ktlint CLI tree Spotless resolves) are checksum-verified in `gradle/verification-metadata.xml` but are in no lockfile, so the recipe first runs `gates/audit-components.py`, which reads that metadata with an XML parser and writes every component that has a JAR artifact (parents, BOMs and module-only components hold no code and are skipped) as a Gradle-lockfile-format list under `build/audit/` (generated, git-ignored, never committed), and then scans that list in the SAME scanner run as the locks. An advisory in a tool-only component fails the audit exactly like one in a locked dependency. The unlocked tool classpaths are therefore still UNLOCKED (a limit of the build tool) but checksum-verified AND audited. Rule `lock-reach` refuses an audit recipe that no longer generates and scans the list, and runs the generator to prove it lists exactly the JAR components of the metadata. The list is as good as the scanner's database: it finds published advisories for exact Maven coordinates, nothing else.
  Measured on this tree: the generator found 279 components on the metadata before the change below and 280 after (194 with a JAR in both) (155 also locked, 39 tool-only: the whole ktlint 1.8.0 CLI tree, clikt, mordant, logback, kotlin-compiler-embeddable 2.2.21, slf4j and others), 86 without. Before the change the audit FAILED on one tool-only component: `logback-core` 1.3.16 (GHSA-jhq6-gfmj-v8fx, GHSA-p47f-322f-whfh, GHSA-qqpg-mvqg-649v, fixed in 1.5.34; pulled by `ktlint-cli` 1.8.0 in Spotless's detached configuration). A component metadata rule in `build.gradle.kts` moves the CLI's logback request to 1.5.34 (the same technique as the guava rule in `service-java`); the metadata was rewritten from an empty `<components>` with a cold dependency cache through the `lock-write` command line (online): removed `logback-classic`, `logback-core`, `logback-parent` 1.3.16, `slf4j-api`, `slf4j-parent` 2.0.7; added `logback-classic`, `logback-core`, `logback-parent` 1.5.34, `slf4j-api`, `slf4j-bom`, `slf4j-parent` 2.0.17; the three lockfiles are byte-identical. After it the audit reported "No issues found" (194 packages in the list), and spotlessCheck, test and architectureTest passed with `--offline` and verification on. Planting `logback-core` 1.3.16 as a JAR component in a scratch copy of the metadata made the audit fail again. Selftest 426 ok, 0 failed (411 before, 15 new cases).
- NOT measured: a cold `make check-fast` that includes its own dependency download (it refuses a cold cache by design), `make image`, the canary, and `make verify` as one target (see the audit line).

A warm run failed with `rm: ...: Permission denied` on the throwaway Gradle home: a bind-mount point inside it was still held when the EXIT trap of `gates/in-jdk.sh` ran, and under `set -e` a failing command in a trap replaces the script's exit code. Every cleanup command in the trap is now guarded (chmod `|| true`, rm retried once after 3 s, then a stderr line) and the command's own exit code wins; the selftest drives it with a stub docker. The race was seen once; its cause (Docker releasing the mount point late) is inferred, not proven. `service-java/template/gates/in-jdk.sh` has the same trap.

## Dependencies, locks, offline

Versions are exact in `gradle/libs.versions.toml`. `gradle.lockfile` (and the buildscript and settings lockfiles)
lock every resolved configuration; `gradle/verification-metadata.xml` carries a SHA-256 for every artifact and plugin.
`make lock-write` is the only way they change.
`security/known-bad-versions.tsv` is a dated, in-repo FLOOR, not an audit: the check (rule `lock-reach`) fails when any
lockfile pins an exact version listed there, with no network, so a template cannot ship a version already known bad.
It knows only what it lists; `make audit` (osv-scanner, online) is the audit and finds the rest. To add a row, append one
TAB-separated line (`group:artifact`, exact versions comma-separated, advisory id, date added `YYYY-MM-DD`, source), then
move the locks to a fixed version with `make lock-write`. The same rule refuses a listed version that `gradle/verification-metadata.xml` still carries as a component (a trusted checksum for a known-bad artifact); `make lock-write` keeps old entries, so after moving a version rewrite the metadata from an empty `<components>` element and a cold Gradle home. With the dependency cache filled once (`make deps`, online), `make
offline-test` runs the whole check under `--network none`, and so does `check-fast` for both of its Gradle invocations:
`gates/in-jdk.sh` runs the container with `--network none` whenever `GRADLE_OFFLINE=1` or `IN_JDK_RO=1`, so the
isolation is the container's, not the `--offline` flag's. The wrapper distribution and jar are pinned by checksum
(`gradle-wrapper.properties`, `image.lock`). The Kotlin compiler runs inside the Gradle process
(`kotlin.compiler.execution.strategy=in-process`): there is no Kotlin daemon to outlive the build or escape the
container's limits.

## Image

`make image` builds the two-stage image: the pinned JDK builds, the pinned distroless Java image runs as `nonroot`
with `-XX:MaxRAMPercentage=75 -XX:+ExitOnOutOfMemoryError`, main class `service.shell.MainKt` (the top-level `main`).
Run it with `--read-only`; there is no shell in it.

## What protects the gates

Code-enforced: `gates/unit-check.sh` pins the infrastructure by sha256 and refuses any file outside a named class
(closed world, symlinks, undecodable files, ancestors with Gradle convention files). On a pull request the workflow
runs the check taken from the BASE ref (`gates/base-check.sh`, also the base's copy). The BASE's parser splits both
copies into exactly one pin table (strict row grammar, sorted, one `BEGIN`/`END` pair, anywhere else a failure) and the
rest; the rest must be byte-identical to the base's, so code, the `ORIGINS` table (which groups a locked or declared
artifact may come from; `--repin` never rewrites it) and the parser itself cannot change in a PR that the base check
vouches for. A PR that only moves pins gets them printed as annotations. Not code-enforced, needs repository settings:
CODEOWNERS on `gates/`, the workflow, `image.lock` and the pin table with required reviews, so that re-pinning is not
self-approving; and branch protection so the workflow cannot be edited away in the same PR.

No scheduled runs: the workflow `kotlin-unit.yml` has no `schedule:` trigger, and the module check (rule `workflow-paths`) refuses one. The dependency audit that a nightly run used to repeat runs inside `make verify` (`verify: check-fast sbom audit`) on every pull request and push, so an advisory published after the last push is not caught until the next one. A team that wants a nightly audit adds a schedule in its OWN repository, knowingly (the check refuses it until that clause is dropped there).

## How a test run is judged

The design is `service-java`'s, unchanged in shape: the verdict is never read from files the tests can write. Before
Gradle runs, the gate and the set of declared tests (`@Test`, `@ParameterizedTest`, `@Property` in a top-level class,
`@ArchTest` fields of its companion, all parsed from the sources with a Kotlin lexer that knows nested comments, raw
strings and templates) are copied outside the unit. The first Gradle invocation (`spotlessCheck architectureTest`)
runs ONLY the five pinned rule classes, so `TestPurity` judges the compiled test bytecode before any contributor test
has executed. The second (`test`) runs the contributor tests with the unit mounted read-only, no network and a
throwaway Gradle home (`IN_JDK_RO=1`). The verdict reads only the copied XML: exactly the declared set, nothing skipped,
aborted, failed, extra or missing, and every test `production.yaml` cites. Then a CANARY: the unit is copied outside the
tree, one fixed edit makes a deposit subtract in `Ledger.kt`, and the test task on the copy must FAIL.
Test method names are plain identifiers: a backtick name (`` `a name with spaces` ``) is refused, because a test id with a
space cannot be cited in `production.yaml` and hides names from every text rule. Threat model, said plainly: the canary
catches a suite that cannot fail by mistake; what stops a hostile test is the allowlist over test bytecode, each rule with
a planted fixture, judged before any contributor test runs, and the closed module world of the test JVM
(`--limit-modules`, no attach). Native mode (`JAVA_NATIVE=1`) has no such boundary and is advisory (refused under `CI=true`).

## Changing the unit

Infrastructure files are PINNED by sha256 inside `gates/unit-check.sh` (rule `pinned-infrastructure`): `Makefile`,
`unit.mk`, `Dockerfile`, `gates/in-jdk.sh`, the workflow, `settings.gradle.kts`, `gradle.properties`, the wrapper files,
`image.lock`, `build.gradle.kts` apart from its `dependencies { }` block, and the five architecture classes. When one must
change, change it AND re-pin in the same change: `gates/unit-check.sh --repin` (in the module tree the same flag is on
`scripts/service-kotlin-check.sh`; it also refreshes the shipped copy).

- Add a dependency: add the line to `gradle/libs.versions.toml` (exact version), reference it as `libs.<alias>` in the
  `dependencies { }` block (only `implementation`, `testImplementation`, `testRuntimeOnly` lines of that shape), then
  `make lock-write` (network; it rewrites the three lockfiles and `gradle/verification-metadata.xml`; review that diff).
- Add a source file: put it under `src/main/kotlin/service/<core|orchestration|shell>/` or `src/test/kotlin/service/`,
  with a `package` equal to its directory, then `make fmt`. A `.java` file, a `.kts` script, a new top-level package or a
  `generated` directory is refused; a test needs a line in `production.yaml` only when it verifies a declared clause.
- Add an environment variable: add it to `shell/Config.kt` (the only reader), document it above, add a test.
- Add a module/subproject: not supported (`build-files` refuses `include(...)`); start a new unit.
- Bump the JDK or a base image: edit `image.lock` (digests), re-pin, rerun `make verify`.

## Not done in this module (stated, not hidden)

- Not proven about recovery: only the in-memory journal exists, so the restart tests re-create a service over a shared list, not over a durable store or a real process restart; the corrupt-journal path is reachable only through a test (nothing in this template can write a bad entry); a failed boot recovery keeps the process alive and unready (the orchestrator, not the process, decides to restart); the recovery tests were proven by mutation by hand, the selftest does not run them.
- Not proven about the audit of tool classpaths: it sees only components that the checksum file lists with a JAR artifact (a tool jar Gradle has never written there is not scanned, and verification would refuse it anyway); it matches exact Maven coordinates against the scanner's advisory database, so an advisory not published there, a vulnerable shaded copy inside a jar, and a vulnerable version range not yet marked in the database are not found; the audit is online and was run here once per module on this tree, the workflow's own `make audit` step was not run; the tool classpaths remain unlocked, so a new tool version is caught only after `make lock-write`.
- Two more limits of the coordinate-based audit: (a) multiplatform ROOT components that carry only a `.module` file (for example the root artifact ids of clikt, mordant and colormath) are not listed, only their `-jvm` siblings are, so an advisory filed against the root id would be missed; (b) a compiler distribution that bundles shaded third-party code (the embeddable Kotlin compiler) is invisible to it.
- `security/known-bad-versions.tsv` lists `logback-classic` and `logback-core` 1.3.16 (the version `ktlint-cli` asks for): the offline check refuses a metadata that still trusts them, so dropping the component rule in `build.gradle.kts` is caught without the online audit. Two selftest cases prove it.
- `make image` (distroless runtime image) was not run, so the image is the design, not a measurement. `make verify` was run step by step, not as one `make` invocation (see the audit-fix pass).
- No mutation score and no coverage floor (reasons in `PRACTICES.md`): the selftest proves the CHECK by mutation, nothing proves the template's tests by mutation.
- The architecture rules cover fewer families than `service-java`'s (18 core, 18 test-code and 12 main-code families, each with a planted fixture, against 14 core and 33 test-code families in the Java version); the test-code families omit, for example, the method-reference and `PrintWriter`-on-a-path rules of the Java version (the text rule in the check still refuses those).
- `--limit-modules` carries `java.xml`, `java.naming`, `jdk.unsupported` and `jdk.crypto.ec` as in `service-java`; the tests pass with them, nobody removed them one by one to see which are needed.
- The neuter script and `make offline-test` were run in this pass (see the timings); the canary step of `check-fast` and a run of the real `make` targets with their host-side steps were not.
- `--limit-modules` and `-XX:+DisableAttachMechanism` apply to the TEST JVMs only; the runtime image does not set them.
- No detekt, no Kover, no Arcmutate, no ktor, no coroutines dependency, no JSON library: each is a decision in `PRACTICES.md`, not an omission.
- No alert rules, promtool tests or RUNBOOK ship with this template (as in `service-java`).
- Kotlin 2.4.21 is pinned; 2.5.0 was five days old when this was written and is not used.
- Host-side steps: `make check-fast` runs its preflight, snapshot, verdict and canary steps (`python3 -I`, a few seconds) on the host, because the canary drives docker from there; only Gradle and the tests run in the container.
