# <SERVICE>

A Scala 3 (JVM, JDK 25) service born at the standard: three zones, tracing context and metrics from the first commit,
health and readiness, config from the environment in one place, graceful shutdown, a digest-pinned non-root image. It
is the Scala sibling of `service-java` and `service-kotlin`: same build image, same gates, same verdict plumbing, so the
three stay comparable. Only what differs is described in depth here.

## Zones

| Zone | Package | May import | Holds |
|------|---------|------------|-------|
| core | `service.core` | itself, `java.lang` value types, immutable `scala.collection` and `Either` | the pure ledger: a balance, `decide(event, alreadySeen): Either[DomainError, Ledger]`, the error ADT |
| orchestration | `service.orchestration` | core, mutable `scala.collection`, `scala.util.control` | the single writer (`LedgerService`), the bounded idempotency window (`SeenWindow`), the `EventStore` (journal) and `Telemetry` ports |
| shell | `service.shell` | everything | HTTP (JDK server), config, logs, W3C trace context, metrics, `Main` |

The core has no I/O, no clock, no randomness, no mutable state (`var`, `lazy val`, `@volatile`, a mutable collection), no
`null`, no `synchronized` and no exception for a domain outcome: a refusal is a `Left(DomainError)`. `ArchitectureSuite`
(ArchUnit over bytecode) fails the build when core reaches orchestration or the shell, when orchestration names a vendor
client, or when anything but `Config` reads the environment. `CorePurity` is the bytecode ALLOWLIST: every type a core
class depends on, every `Predef` method it calls, every field it declares and every opcode it uses is judged from the
class file. One package per file, equal to its directory.

## Configuration (`Config`, the only reader of the environment)

`SVC_HOST` (default `127.0.0.1`), `SVC_PORT` (8080), `SVC_REVISION` (`dev`), `SVC_DRAIN_MILLIS` (2000),
`SVC_SHUTDOWN_MILLIS` (10000), `SVC_IDEMPOTENCY_WINDOW` (100000, 1 to 1000000). `Config.from` returns a
`Left(ConfigError)` naming the variable, never the rejected value; `Main` logs it and exits with status 2 before
anything is built.

## Idempotency window

A re-delivered event id is answered `duplicate` and not applied, but only while the id is inside the window: the ids of
the last `SVC_IDEMPOTENCY_WINDOW` APPLIED events (default 100000, cap 1000000; memory is one set entry plus one queue
entry per id). Beyond it the oldest id is forgotten, so **a retry older than the window is treated as a new event and
applied again**. Size the window above your clients' maximum retry horizon, counted in applied events. The index is not
in the core: a core value that carried the set would copy it on every applied event and could never forget an id.

The journal is the source of truth, and recovery is part of boot, not an option. `LedgerService.recover(journal)` returns
`Either[RecoveryError, Unit]` and runs ONCE, before the first command:

- It applies EVERY journal entry, in order, whatever the idempotency window says. The journal holds only admitted events,
  and it may legitimately hold one id twice (the id left the bounded window between its two applications); consulting the
  window on replay would make the rebuilt balance differ from the journal whenever the window is larger at recovery.
- An id that occurs twice ends in the rebuilt window at the position of its LAST occurrence (adding a member moves it to the
  back), so later evictions drop the right id. The window rebuilt with the same size equals the live one, members and order
  (a ScalaCheck property).
- An entry the core refuses (an invalid event, a withdrawal the balance cannot cover) FAILS the recovery with
  `RecoveryError.Refused(index, id, reason)`; its message names the entry's index and id and never an amount. Nothing is
  published, the state stays empty, and the service refuses `apply` and `balance` (an exception from the service, 503 over
  HTTP) until it is rebuilt over a good journal. A refused entry is never skipped.
- A second call, or one after a command, returns `RecoveryError.NotFresh` and changes nothing: it cannot fold onto state.
- The balance gauge is published once, on success, best effort (a failing gauge does not undo a recovery).

`Main.build` recovers from the store before it serves anything. `/readyz` is 503 until recovery succeeded and stays 503
after a failed one (the process stays up, so the failure is visible; `/healthz` stays 200). Readiness reads a volatile flag,
not the writer's lock, so a slow journal append cannot make it hang. The in-memory `MemoryStore` is process lifetime only
and unbounded; a durable `EventStore` replaces it behind the same port. Nothing a reporter does (a failing counter, a failing
span) can change the state: it moves only after the journal accepted the event. Tests: a restart rebuilds from the journal
and a failing reporter leaves state and journal intact (`LedgerServiceSuite`, `ServiceSuite`); a refused entry, replay without
the window, the last-occurrence position (live window 1, journal a, b, a; recover with window 3; apply c, d; then `a` is the
duplicate and `b` applies), recover-once and readiness are each a test with a mutation that turns it red.

## Surface

`GET /healthz`, `GET /readyz` (503 while draining), `GET /metrics` (Prometheus text), `GET /balance`,
`POST /deposit` and `POST /withdraw` with `id` and `amount` query parameters (200 applied or duplicate, 409 rejected,
400 invalid, 405 wrong method). An incoming `traceparent` is continued (same trace id, fresh span id, the caller's span as
parent) and the response carries the span's own `traceparent`; the ids are in the access log line. Spans are delivered to a
`SpanSink` that discards by default: exporting them (an OpenTelemetry bridge) is the integrator's decision and no
vendor SDK is in the build. `observability/` lists every metric series and span; `ObservabilityContractSuite` compares both
files with a real scrape and real spans, in both directions.

## Alert rules

Alert rules (promtool-tested, pinned in `observability/image.lock`): `observability/alerts/scala.rules.yml` with its tests in `scala.rules.test.yml`; one runbook section per alert in `observability/RUNBOOK.md`.
The set is the same in every service template, so one dashboard or alert file serves them all; thresholds are conventions, tune them per service. Run the tests (the pin is `observability/image.lock`):

`docker run --rm --network none -v "$PWD/observability/alerts:/t:ro" --entrypoint promtool quay.io/prometheus/prometheus:v3.16.0@sha256:9332054523223e2ddc18d8101799d54a4a8d823b030c53216f063a6c117773cd test rules /t/scala.rules.test.yml`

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
| SvcCommandsFailedRatioHigh | `svc_commands_total` | page |
| SvcJournalAppendFailing | `svc_commands_total` | page |
| SvcCommandsRejectedRatioHigh | `svc_commands_total` | warning |
| SvcCommandsInvalidRatioHigh | `svc_commands_total` | warning |

No latency alert: the template exports no histogram or summary, and none is invented here. No restart or crash-loop alert: the runtime exposes no process start-time series (the exposition carries no JVM or process series); a crash loop shows as restarts in your orchestrator and as `SvcMetricsAbsent` flapping.
No duplicate-ratio alert: a re-delivered id is the idempotency contract working. No idempotency-window alert: the window is a count, and no metric reports its fill.


## Scala decisions, with their reasons

- **Scala 3.9.0, the current LTS line** (3.9 LTS opened 2026-09-03; the previous LTS, 3.3, still gets patches: 3.3.9 shipped
  the day this was written). 3.9.0 is the first release of the line; 3.10 is the "Next" line. Reversal: move to 3.9.x when it
  exists and the pins below still lock and verify.
- **Gradle with its Scala plugin, not sbt.** The supply-chain machinery of this repository (dependency locking, a checksum
  file with `verify-metadata` on, the known-bad floor reading that file, the audit over locks plus the metadata-derived
  list, offline builds under `--network none`) is built on Gradle and proven in the two JVM siblings. sbt is the more common
  choice in Scala projects and has the better incremental compiler, cross-building and plugin ecosystem; a team that picks
  this template gives those up, and gives up `scalafmt` and `scalafix` as sbt plugins (scalafmt runs through Spotless here;
  scalafix is not part of the template). Gradle's Scala plugin supports Scala 3 with locking and verification ON (shown by
  the gates below), so nothing in this module is weakened for it.
- **The compiler is locked.** `scala { scalaVersion = libs.versions.scala.get() }` makes the plugin resolve the Scala 3
  compiler, its sbt bridge and its transitive tree in the configuration `scalaToolchainRuntimeClasspath`, and Zinc in `zinc`.
  Both are in `gradle.lockfile` and checksum-verified. Without that property the compiler is resolved in a detached
  configuration that no lock reaches.
- **What stays unlocked** (said plainly): the Spotless formatter classpath (scalafmt, resolved by Spotless in a detached
  configuration; checksum-verified in the metadata and audited from it, but a new scalafmt version is caught only after
  `make lock-write`), the Gradle distribution itself (`distributionSha256Sum` and the wrapper jar hash in `image.lock`), and
  the JDK and runtime images (digests). Gradle's own plugin classpath is locked (`buildscript-gradle.lockfile`).
- **Compiler flags are the lint policy** (`build.gradle.kts`, pinned exactly by the check; a flag outside the list fails):
  `-Werror` (a warning fails the build), `-deprecation -feature -unchecked`, `-source:future` (the migration-ready language
  mode), `-Yexplicit-nulls` (`null` is a separate type; Java values are `T | Null` and need `.nn` or a check),
  `-language:strictEquality` (`==` between unrelated types does not compile; enums and `Event` derive `CanEqual`),
  `-Wunused:all`, `-Wvalue-discard`, `-Wnonunit-statement`, `-Wimplausible-patterns`, `-Wshadow:all`, `-Wsafe-init`. The test
  sources get the same list minus `-Wnonunit-statement` (an `intercept` result, a buffer's `+=`).
- **Tests: MUnit with ScalaCheck properties** (`munit-scalacheck`), run through Gradle's JUnit 4 runner because that is how
  MUnit reports to Gradle. JUnit 4 is therefore on the test classpaths only (the check refuses it on the main ones), and
  test code may not use its API. A test id in `production.yaml` is `file::title`, the exact string given to `test(...)` or
  `property(...)`; titles are plain string literals, unique per class.
- **No framework, no effect system, no JSON library.** The JDK's `HttpServer` (one virtual thread per request), a small
  W3C trace-context parser, a Prometheus text writer, a JSON line writer. The only runtime dependency is
  `scala3-library_3` (which brings `scala-library`). Reversal: a service with real routing or a client library adds one,
  exact-versioned, locked and verified like the rest.
- **One Java file.** `src/test/java/service/architecture/Opcodes.java` reads opcodes with the JDK's final class-file API
  (`java.lang.classfile`). The Scala 3.9 compiler cannot load that package (a cyclic reference in the JDK's own signatures),
  so the opcode scan (null constant, monitors) lives in Java and the rules that call it are Scala. It is a test file, pinned.

## Gates

`make check-fast` (about 80 s warm on a laptop, 2 CPUs): `preflight` (the hermetic check, `gates/unit-check.sh`: pins,
locks, verification metadata, zones, test sources), then in the pinned JDK container with the network cut: `spotlessCheck`
(scalafmt) and `architectureTest` (compile with warnings as errors, the zone rules, the purity allowlist, the planted
violation fixtures); then `test` (MUnit and ScalaCheck) with the unit read-only; then the runner-totals verdict (zero
tests, a skipped, aborted, extra or missing test fails) and the canary. `make verify` adds the SBOM (CycloneDX) and the
dependency audit. `make deps` fills the Gradle home once, online. `make lock-write` rewrites the locks and the checksum
file from a cold Gradle home (the only target that may).

Planted-violation fixtures (`src/test/scala/service/archfixtures/<family>/Bad.scala`), each judged by the same engine and
required to be refused for its own reason by `PurityNegativeSuite`: `clock`, `nanotime`, `instant`, `javarandom`,
`scalarandom`, `uuid`, `thread`, `javaio`, `nio`, `sysenv`, `getenv`, `println`, `exit`, `objectvar`, `classvar`, `lazyval`,
`nullconst`, `throwing`, `requires`, `atomic`, `mutable`, `future`, `source`, `process`, `reflect`, `monitor`, `shell`,
`orchestration`, plus `clean` (the green control that proves the engine does not refuse everything).

## Dependencies, locks, offline

Versions live in `gradle/libs.versions.toml`, exact; the build file spells none. Every configuration is locked
(`gradle.lockfile`, `settings-gradle.lockfile`, `buildscript-gradle.lockfile`) and every artifact is verified by
`gradle/verification-metadata.xml` (`verify-metadata` on; no `trusted-artifacts`, no `ignored-keys`; signatures are off:
checksums prove the bytes did not change, not that they are benign). Only Gradle writes the metadata, through
`make lock-write`. The only repositories are `mavenCentral()` and `gradlePluginPortal()`. `security/known-bad-versions.tsv`
is a dated offline floor: the check refuses a lock line or a trusted component on it.

The audit (`make audit`, network, fails closed) runs `gates/audit-components.py`, which reads the checksum file and writes
every component that has a JAR as a lockfile-format list under `build/audit/` (generated, git-ignored), and scans that list
in the same osv-scanner run as the three locks. At the pinned versions the Scala compiler's tree (scaladoc's jackson and
jsoup, jline) and Zinc (log4j 2.17.1) carried published advisories; `build.gradle.kts` raises each to the fixed release in
those two configurations (`toolFixes`), the lock and the checksum file hold the fixed versions, and the deny list names the
old ones. Drop an entry when a Scala or Gradle release brings a fixed one.

## Image

`make image` builds the two-stage image: the pinned JDK builds (`installDist`), the pinned distroless Java image runs as
`nonroot` with `-XX:MaxRAMPercentage=75 -XX:+ExitOnOutOfMemoryError`, main class `service.shell.Main`. Run it with
`--read-only`; there is no shell in it.

## What protects the gates

Code-enforced: `gates/unit-check.sh` pins the infrastructure by sha256 and refuses any file outside a named class (closed
world, symlinks, undecodable files, ancestors with Gradle convention files). On a pull request the workflow runs the check
taken from the BASE ref (`gates/base-check.sh`, also the base's copy). The BASE's parser splits both copies into exactly one
pin table and the rest; the rest must be byte-identical to the base's, so code, the `ORIGINS` table (which groups a locked or
declared artifact may come from; `--repin` never rewrites it) and the parser itself cannot change in a PR that the base check
vouches for. Not code-enforced, needs repository settings: CODEOWNERS on `gates/`, the workflow, `image.lock` and the pin
table with required reviews, so that re-pinning is not self-approving; and branch protection so the workflow cannot be edited
away in the same PR. The check never executes a file of the unit it judges, `gates/audit-components.py` included (it is
pinned and proven by the module's selftest, which runs it on planted metadata).

## How a test run is judged

The verdict is never read from files the tests can write. Before Gradle runs, the gate and the set of declared tests
(`test("...")` and `property("...")` calls in a top-level class that extends a MUnit suite, parsed from the sources with a
Scala lexer that knows nested comments, triple-quoted strings and splices) are copied outside the unit. The first Gradle
invocation (`spotlessCheck architectureTest`) runs ONLY the two pinned rule suites, so the purity rules judge the compiled
classes before any contributor test has executed. The second (`test`) runs the contributor tests with the unit mounted
read-only, no network, a throwaway Gradle home, and a closed module world (`--limit-modules`, no attach). The verdict reads
only the copied XML: exactly the declared set, nothing skipped, failed, extra or missing, and every test `production.yaml`
cites. Then a CANARY: the unit is copied outside the tree, one fixed edit makes a deposit subtract in `Ledger.scala`, and
the test task on the copy must FAIL. Native mode (`JAVA_NATIVE=1`) has no such boundary and is advisory (refused under `CI=true`).

## Changing the unit

Pinned infrastructure (Makefile, `unit.mk`, Dockerfile, `gates/`, `build.gradle.kts` minus its dependencies block, settings,
properties, wrapper, `image.lock`, `.scalafmt.conf`, the rule suites and the workflow) is changed WITH its pin:
`gates/unit-check.sh --repin`. A new dependency is a catalog line, a `make lock-write` and a reviewed diff of the three
locks and the metadata. A new source file goes under one of the three zones, one package per file. A new test is a
`test("a plain unique title")` call in a top-level suite, cited in `production.yaml` when it carries a contract clause.

## Not done in this module (stated, not hidden)

- The Scala 3.9.0 compiler distribution bundles shaded third-party code, and `zinc-persist-core-assembly` is a shaded
  assembly; a coordinate-based audit (exact Maven coordinates against the scanner's database) cannot see a vulnerable copy
  inside either. It also cannot see a component the checksum file lists without a JAR (a `.pom` or `.module` only), an
  advisory not yet published, or an Scala-specific advisory filed against a coordinate the scanner does not map.
- The test-code bytecode allowlist (`TestPurity` of the Kotlin and Java templates) is NOT ported: contributor tests are
  judged by the text rules in the check (exit, halt, shutdown hooks, skips, reflection, file writes, JDK tool APIs), the
  closed module world, the read-only mount, the verdict taken from copied reports, and the canary. A test that reaches a
  forbidden effect through an indirection the text rules do not see is not caught by bytecode here.
- Core purity covers the families listed above with a planted fixture each; a mutable collection reached only through a
  library the allowlist does not name is refused (the list is an allowlist), but an array field is final and not examined.
- `make image` (distroless runtime image) and the SIGTERM exit status of the container were not run: the service was run
  from the installed distribution in the pinned JDK image and answered its routes, the image is the design.
- No mutation score and no coverage floor: the selftest proves the CHECK by mutation, nothing proves the template's tests by
  mutation beyond the canary.
- Scala-specific rules not enforced: exhaustivity of every `match` beyond the compiler's own warning, implicit and `given`
  hygiene, and macro use (none in the template; a library that brings macros is judged at review).
