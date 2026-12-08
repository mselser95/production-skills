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
`SVC_IDEMPOTENCY_WINDOW` (100000, range 1..1000000): how many of the most recent applied event ids the service remembers.

## Idempotency window

The core `Ledger` holds only the balance and decides from `(ledger, event, alreadySeen)`; it never remembers ids, so a
ledger costs O(1) however many events it has absorbed. The seen-id index (`SeenWindow`: a hash set plus a deque, a FIFO
count window of the last N APPLIED ids, insert, evict and contains all O(1)) is owned by `LedgerService`, which checks it,
appends to the journal and then inserts into it under the one service lock, so two concurrent requests with the same id
apply it once and a failed append leaves the id unseen (a retry applies). A count window has an exact memory bound and
needs no clock. A retry older than the window is applied again: size `SVC_IDEMPOTENCY_WINDOW` above the clients' maximum
retry horizon (events per retry period). `LedgerService.recover(journal)` rebuilds the balance and the window from the
journaled events (the journal is the source of truth, so a crash between the append and the index update cannot double
apply on replay). This template's journal is `MemoryStore` (process lifetime) and `Main` starts empty, so across a restart
the window starts empty until a durable store feeds `recover`: a duplicate that spans a restart is not detected unless the
store replays. `recover` publishes the rebuilt balance to telemetry once, when the replay ends, so the balance gauge is right before the first
event after a recovery (no span and no command counter: nothing was applied).
A journal entry the core refuses on replay (an invalid event, or a withdrawal the rebuilt balance cannot cover) is corruption:
`recover` throws `IllegalStateException` naming the entry and the service then refuses `apply` and `balance`, so it never serves
a ledger rebuilt from part of the journal (`aCorruptJournalFailsTheRecoveryAndTheServiceDoesNotServe`). Replay trusts the journal over
the window: an id journaled twice (applied again after it left the window) is replayed twice even if the window has grown since.
Restart behaviour is pinned by `aRestartedWriterRebuildsTheBalanceAndTheSeenIdsFromTheJournal` (balance, duplicates, one balance
publication), `afterRecoveryExactlyTheMostRecentIdsAreRememberedInOrder` (window of N, journal longer than N) and
`anAppendThatLandedBeforeTheCrashIsVisibleAfterTheRestart`; `theJournalIsAppendedBeforeTheStateAdvances` pins the write order.
After replay the window is ordered by each id's LAST journaled application (`SeenWindow.refresh`, recovery only; the live path is
unchanged), so an id journaled twice sits at the back as it did live (`anIdJournaledTwiceSitsAtItsLastApplicationAfterRecovery`;
properties in `RecoveryWindowProperties`: the same window rebuilds the live window in order, a larger one keeps the last distinct
ids by last occurrence). `recover` runs ONCE, on a fresh service: a second call throws instead of folding
the journal onto existing state (which would double the balance); it never resets and touches nothing (a recovered service stays recovered, a failed one stays failed), and a failure INSIDE the fold leaves the
service not serving. The service FAILS CLOSED: `apply` and `balance` throw `NotServingException` (HTTP 503, body `unavailable`) unless
recovery has SUCCEEDED, so a service that never called `recover` does not serve from an empty ledger and an empty window (`Main` also
recovers before `HttpApi.start()`). Readiness includes recovery: `/readyz` answers
503 `recovering` until `recover` has succeeded, 503 `recovery failed` after a failed one (liveness stays 200), 503 `draining` while
draining; `Main` calls `recover` over `MemoryStore.entries()` at boot (a no-op here), the shape a durable store keeps.
Not proven: recovery against a durable store (none ships here), and a crash BETWEEN the journal append and a reply to the caller
is seen by the caller as an error while the event is in the journal: a retry with the same id is then a duplicate, as intended.

Memory: an event id is at most 64 characters (`Event.MAX_ID_LENGTH`, enforced by `Event.valid()` before any id reaches the
index, so a longer id is INVALID), about 200-300 bytes of heap per remembered id with the hash-set and deque overhead; the
cap of 1,000,000 ids is therefore roughly 200-300 MB, below the runtime's default heap, which is why the range stops there.
The core-purity rule that keeps ids out of the ledger refuses any `Collection` or `Map` field in core (arrays are not
checked by it; a separate rule refuses array state); a value that needs a fixed list of items changes the rule in a reviewed
change. The in-memory journal (`MemoryStore`) grows by one entry per applied event: it is unbounded and process-lifetime
only, a stand-in for a durable store, and is not redesigned here.

Order inside `LedgerService.apply`, all under the one service lock: decide (the duplicate check reads the index), append to
the journal, then advance the ledger, then insert the id. The journal is appended BEFORE any in-memory state changes, and a
failed append throws with the balance and the index untouched (`aFailingJournalLeavesTheStateUnchanged`,
`aFailedAppendLeavesTheIdUnseenSoARetryApplies`).

## Surface

`GET /healthz`, `GET /readyz` (503 while draining), `GET /metrics` (Prometheus text), `GET /balance`,
`POST /deposit?id=&amount=`, `POST /withdraw?id=&amount=`. A W3C `traceparent` is continued and returned.

## Alert rules

Alert rules (promtool-tested, pinned in `observability/image.lock`): `observability/alerts/java.rules.yml` with its tests in `java.rules.test.yml`; one runbook section per alert in `observability/RUNBOOK.md`.
The set is the same in every service template, so one dashboard or alert file serves them all; thresholds are conventions, tune them per service. Run the tests (the pin is `observability/image.lock`):

`docker run --rm --network none -v "$PWD/observability/alerts:/t:ro" --entrypoint promtool quay.io/prometheus/prometheus:v3.16.0@sha256:9332054523223e2ddc18d8101799d54a4a8d823b030c53216f063a6c117773cd test rules /t/java.rules.test.yml`

Required metrics (the series the rules select; each is in `observability/emitted-metrics.yaml` and exported by this template):

- `svc_build_info`
- `svc_commands_total`

| Alert | Series | Severity |
|-------|--------|----------|
| SvcMetricsAbsent | `svc_build_info` | page |
| SvcJournalAppendFailing | `svc_commands_total` | page |
| SvcCommandsRejectedRatioHigh | `svc_commands_total` | warning |
| SvcCommandsInvalidRatioHigh | `svc_commands_total` | warning |

No latency alert: the template exports no histogram or summary, and none is invented here. No restart or crash-loop alert: the runtime exposes no process start-time series (the exposition carries no JVM or process series); a crash loop shows as restarts in your orchestrator and as `SvcMetricsAbsent` flapping.
No duplicate-ratio alert: a re-delivered id is the idempotency contract working. No idempotency-window alert: the window is a count, and no metric reports its fill.


## Gates

`make check-fast`: `make preflight` first (hermetic, no JDK, no docker: a few seconds; locks, pins, closed file
set, image, zones, test sources parsed), then the Gradle part: Spotless (google-java-format), Error Prone with
NullAway at error level, JUnit and jqwik tests, the architecture test, and finally the runner's XML totals
(tests > 0, no failure, error or skip) and the cited tests by name. The Gradle part is NOT a two-minute gate cold. Measured in a 2-CPU container: on the PREVIOUS head (the whole Gradle home copied for the test run) `make deps` (the one online step) 208 s cold and
`make check-fast` 102 s, then 83 s on the next run; on an EARLIER head (PR #140, before the ledger change; read-only dependency cache and wrapper distribution, network off) `make deps` 74 s
(host artifact cache warm) and one `make check-fast` 60 s with the cache filled, with `architectureTest` 13 tests and `test` 20 tests, 0 failures, canary red
as required. On THIS head (restart tests added): `architectureTest` 13 tests and `test` 43 tests, 0 failures; `make check-fast` ok in 70 s with the cache filled and the network off, run through `make` (the canary failed as required). On the head before it (the ledger seen-id index moved out of core): `architectureTest` 13 tests and `test` 31 tests, 0 failures, about 19 s warm with Fail-closed pass (the hole: a service that never called `recover` served from an empty ledger and an empty window): `test` 43 tests before, 47 after (4 new, one pinning that a second `recover` leaves the service as it was), `architectureTest` 13, 0 failures.
the network off, with the Gradle steps assembled by hand in the JDK image (the same invocations as the Makefile) rather than run through
`make check-fast`; the canary was checked by hand (the planted ledger defect failed 22 of 31 tests); the neuter script was not run on this head (it did
not finish inside the two-minute limit). The preflight alone is a few seconds. Timings move a lot with cache state. NOT run on this head: `make verify` (PIT mutation threshold, CycloneDX SBOM,
osv-scanner audit), `make image` (the runtime image) and the scanner image; their descriptions below are the design, not a measurement.
`make verify`: check-fast, PIT mutation threshold (core and orchestration), CycloneDX SBOM, osv-scanner audit.
Not gated: line coverage, load, the network edge.

## Dependencies, locks, offline

Versions are exact in `gradle/libs.versions.toml`. `gradle.lockfile` (and the buildscript and settings
lockfiles) lock every resolved configuration; `gradle/verification-metadata.xml` carries a SHA-256 for every
artifact and plugin. `make lock-write` is the only way they change.
`security/known-bad-versions.tsv` is a dated, in-repo FLOOR, not an audit (same format and rule as the Kotlin module): the
check (rule `lock-reach`) fails when a lockfile pins an exact version listed there, or when `gradle/verification-metadata.xml`
still carries a listed version as a component, with no network. `make audit` (osv-scanner, online) is the audit. Gradle keeps
old entries when `make lock-write` rewrites the metadata, so after moving a version rewrite the metadata from an empty
`<components>` element and a cold Gradle home. The metadata in this tree was rewritten that way: the diff removes only
`guava 33.7.1-jre` (jar, module) and `guava-parent 33.7.1-jre` (pom), adds nothing, and the lockfiles are byte-identical.
A second pass removed `guava 33.6.0-jre` (jar, module, parent pom; the same advisory covers it, the scanner confirmed): Spotless resolves
google-java-format in a DETACHED configuration, which neither dependency locking nor a `resolutionStrategy` reaches, and the formatter's
metadata asks for guava 33.6.0-jre. A component metadata rule in `build.gradle.kts` moves that one request to 33.7.2-jre (the locked
annotation-processor configuration still resolves 33.8.0); the formatter's classpath stays UNLOCKED, which is a limit of Spotless, and is
checksum-verified. The rewrite also swapped `error_prone_annotations` 2.47.0 for 2.50.0 and dropped `jspecify` 1.0.0, which only the old guava needed.
`make audit` (osv-scanner, online) is the audit, and it covers more than the locks: tool classpaths that dependency locking cannot reach (Spotless's google-java-format classpath, a detached configuration) are checksum-verified in `gradle/verification-metadata.xml` but are in no lockfile, so the recipe first runs `gates/audit-components.py`, which reads that metadata with an XML parser and writes every component that has a JAR artifact (parents, BOMs and module-only components hold no code and are skipped) as a Gradle-lockfile-format list under `build/audit/` (generated, git-ignored, never committed), and then scans that list in the SAME scanner run as the locks. An advisory in a tool-only component fails the audit exactly like one in a locked dependency. The unlocked tool classpaths are therefore still UNLOCKED (a limit of the build tool) but checksum-verified AND audited. Rule `lock-reach` refuses an audit recipe that no longer generates and scans the list, and runs the generator to prove it lists exactly the JAR components of the metadata. The list is as good as the scanner's database: it finds published advisories for exact Maven coordinates, nothing else.
Measured on this tree (host python for the generator, the pinned scanner image, online): the generator found 242 components, 160 with a JAR (159 of them also locked, 1 tool-only: `error_prone_annotations` 2.50.0), 82 without; the audit over both locks and the list reported "No issues found" (160 packages in the list). Planting `logback-core` 1.3.16 as a JAR component in a scratch copy of the metadata made the audit fail with GHSA-jhq6-gfmj-v8fx, GHSA-p47f-322f-whfh and GHSA-qqpg-mvqg-649v (rc 1 from the scanner). Selftest 410 ok, 0 failed (395 before, 15 new cases: audit-recipe mutations, 2 generator mutations caught by the pin, 1 case that a tampered generator is not executed, 4 direct generator cases, 1 green control, 2 logback cases; the check never runs the unit's generator).
Measured (CI image, `--cpus 2`, load about 56): selftest 395 ok (385 before, 10 known-bad cases), 87 s; `make check-fast`
equivalent on a cold-filled cache with verification on, network off: 13 architecture and 31 unit tests, 15 s and 14 s;
SBOM 13 s. With the dependency cache filled once,
`make offline-test` runs the whole check under `--network none`. `check-fast` does the same for both of its Gradle invocations: `gates/in-jdk.sh` runs the container with `--network none` whenever `GRADLE_OFFLINE=1` or `IN_JDK_RO=1`, so the isolation is the container's, not the `--offline` flag's. The wrapper distribution and jar are pinned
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

No scheduled runs: the workflow `java-unit.yml` has no `schedule:` trigger, and the module check (rule `workflow-paths`) refuses one. The dependency audit that a nightly run used to repeat runs inside `make verify` (`verify: check-fast mutation sbom audit`) on every pull request and push, so an advisory published after the last push is not caught until the next one. A team that wants a nightly audit adds a schedule in its OWN repository, knowingly (the check refuses it until that clause is dropped there).

## How a test run is judged

`make check-fast` does not take the verdict from files the tests can write. Before Gradle runs, the gate and the set
of declared tests (`@Test`, `@ParameterizedTest`, `@Property`, `@ArchTest` in top-level classes, parsed from the
sources) are copied to a directory outside the unit. ORDER: the first Gradle invocation (`spotlessCheck
architectureTest`) compiles and runs ONLY the five pinned rule classes (`ArchitectureTest`, `CorePurity`,
`PurityNegativeTest`, `TestPurity`, `TestPurityTest`; `architectureTest` filters on their fully-qualified names and the
gate checks that list), so `TestPurity` judges the compiled test bytecode before any contributor test has executed;
its XML is copied into the snapshot directory. The second invocation (`test`) runs the contributor tests with the unit
mounted READ-ONLY (`IN_JDK_RO=1`: only `build/` and `.gradle/` (the project history Gradle needs to see the compiled classes as up to date) are writable, so `src/`, `gates/`, the Makefile, Gradle
and lock files and `.github` reject writes with EROFS; Gradle refuses a project directory it cannot write, so `/work` itself is an empty
tmpfs and each top-level entry of the unit is mounted `:ro` inside it; inside the writable `build/`, what the JVM EXECUTES
is read-only too: `build/classes` (main AND test classes), `build/resources`, `build/generated` and `build/libs` are `:ro`, and
the paths the `test` task was measured writing (files newer than the purity invocation's last report) are
`build/test-results/test` (XML and `binary/`), `build/reports/tests/test`, `build/reports/problems`, `build/tmp/test` and, in
`.gradle/`, the execution history, file hashes, checksums and output-cleanup bookkeeping (jqwik's database lands on the
`/work` tmpfs and is discarded); `make check-fast`
wipes `build/` and `.gradle/` (the project's, not the Gradle home) first, so the classes the tests run were compiled from the
sources by the purity invocation) and the Gradle home replaced by a throwaway copy (the cached
distribution, compiled build scripts and init scripts a test could poison are never the real ones); its XML is copied
out too. The verdict (`--test-reports --results`) reads only those copies. It requires exactly the declared set (class and
method), nothing skipped, aborted, failed, extra or missing (a test disabled at run time by an extension is a
skipped testcase: RED), and every test `production.yaml` cites. Then a CANARY: the unit is copied outside the tree,
the gate checks the copy still passes its own rules, one fixed edit is applied to `core/Ledger.java` (a deposit
subtracts), and `gradlew test` on the copy (also read-only, throwaway home) must FAIL with at least one failed test;
a suite that stays green cannot fail ("the test run cannot fail"). The canary costs one more compile and test run
(see timings). A test that rewrites its own source after the purity invocation cannot: the tree is read-only.
Main code is held too, in THREE closed-world layers (a denylist by package lost five times; each layer now names what is
allowed and refuses the rest, and the load-bearing one acts where names are RESOLVED):
1. JVM (load-bearing, `build.gradle.kts` `tasks.test`): the contributor-test JVM runs `--limit-modules=java.base,java.logging,
   java.net.http,jdk.httpserver,java.xml,java.naming,jdk.unsupported,jdk.crypto.ec` and `-XX:+DisableAttachMechanism`; no
   `-XX:+EnableDynamicAgentLoading` (no mockito, no jacoco here). `jdk.jshell`, `jdk.attach`, `jdk.jdi`, `java.compiler`,
   `jdk.compiler`, `java.management`, `jdk.management.agent` and `java.instrument` are not in the module graph, so no test or main
   code can resolve them, whatever the bytecode or the strings say. `gradle-shape` requires each flag, the exact module list (an
   extra module is RED), `--offline` in both Gradle invocations and the cold-cache refusal (`make deps` warms the cache once, online).
   Needed: java.logging (JUnit platform, OpenTelemetry, micrometer), java.net.http (tests' `HttpClient`), jdk.httpserver
   (`HttpApi`). GUESSES the next real run must confirm or drop: java.xml, java.naming, jdk.unsupported, jdk.crypto.ec (Gradle test
   worker, JUnit reports, the OTLP exporter's HTTP stack); a missing module shows as NoClassDefFoundError in the first test run.
2. Bytecode (`TestPurity.mainRules`): main classes depend ONLY on: the unit's own `service..` packages; `java.lang` minus
   `Runtime` (the pinned `Main` only, for its drain watchdog), `Process*`, `ClassLoader`, `SecurityManager`, `Compiler`, `Module`,
   `ModuleLayer`, `StackWalker`, `ScopedValue`; the named `java.io`/`java.net` types (`IOException`, `UncheckedIOException`,
   `OutputStream`, `PrintStream`, `InetSocketAddress`, `URI`); `java.util` minus `ServiceLoader`, `Scanner`, `Formatter`,
   `Formattable`, `ResourceBundle*`, `Properties`; `java.util.{concurrent,function,stream,regex}..`, `java.time..`, `java.math..`,
   `java.nio.charset..`, `java.lang.{annotation,runtime}..`, `com.sun.net.httpserver` (not `.spi`); the third-party packages main
   really imports (`io.opentelemetry.{api,context,sdk,sdk.trace,exporter.otlp.trace}`, `io.micrometer.{core.instrument,
   prometheusmetrics}`, `io.prometheus.metrics.core.metrics`, `org.jspecify.annotations`). Every `jdk.*`, `com.sun.*` other than the
   HTTP server, `sun.*`, `javax.*`, `java.lang.{foreign,reflect,invoke,instrument,management}`, `java.rmi`, `java.sql`, `java.util.{zip,
   logging,spi,prefs,jar}` is refused by default. `java.lang.invoke` stays refused outright: ArchUnit does not report the synthetic
   invokedynamic bootstrap (lambdas, string concat, records) as a dependency, and the shipped code passed the earlier rule that
   banned the package, so the stricter form is kept. The call rules still cover what an allowed type can do (`System.set*`,
   `Class.forName`, `Files` writes, exit), and `Runtime.halt`/`addShutdownHook` are legal only in the pinned `Main`. Tests may not
   call or reference ANY method named `main` (`Main.main` installs a shutdown path that halts with 0) nor `Runtime` at all.
   `TestPurityTest` evaluates this on the real main classes and on one planted fixture per family (jshell, attach, jdi, javax.tools,
   ToolProvider, management, foreign, ModuleLayer, ServiceLoader, shutdown hook, ...).
3. Text (`main-purity`, `test-sources`; defence in depth, strings stripped): every import or qualified name in main sources must be
   inside the same allowlist families, wildcard imports of non-`service` packages are refused, the bare java.lang names above are
   refused, and test sources may not name `jdk.*`, `com.sun.*`, `javax.tools|management|script`, `java.lang.management|foreign|
   instrument`, `ToolProvider`, `JShell`, `VirtualMachine`, `ModuleLayer` or call `main`. A string literal naming a class is fine.
Residual: a main class that is needed and not on these lists must be added to `TestPurity` (a reviewed change; the third-party list
is the one most likely to need a first-run correction). Layers 2 and 3 are not what stops an attack; layer 1 is.
The check also asserts it ran every rule under the filter it was given (`self-count`: a section that reassigns `--only`
is RED).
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
What a test can still write, in container mode (the default): `build/`, `.gradle/`, `/tmp` and the throwaway Gradle home copy (daemon state, native libraries, compiled build scripts; the wrapper distribution and the dependency cache are mounted read-only from the real home); no network; nothing else in the unit. Only `check-fast` is this boundary: `make test`, `make deps` and `verify`'s PIT run (`unit.mk`) run contributor code with network, a writable tree and the persistent Gradle home, and `build/` and `.gradle/` are host bind mounts that persist (`check-fast` wipes them first, `Makefile`). It cannot reach the rest of the host: the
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

## Not done in this module (stated, not hidden)

- Not proven about the audit of tool classpaths: it sees only components that the checksum file lists with a JAR artifact (a tool jar Gradle has never written there is not scanned, and verification would refuse it anyway); it matches exact Maven coordinates against the scanner's advisory database, so an advisory not published there, a vulnerable shaded copy inside a jar, and a vulnerable version range not yet marked in the database are not found; the audit is online and was run here once per module on this tree, the workflow's own `make audit` step was not run; the tool classpaths remain unlocked, so a new tool version is caught only after `make lock-write`.
- Two more limits of the coordinate-based audit: (a) multiplatform ROOT components that carry only a `.module` file (for example the root artifact ids of clikt, mordant and colormath) are not listed, only their `-jvm` siblings are, so an advisory filed against the root id would be missed; (b) a compiler distribution that bundles shaded third-party code (the embeddable Kotlin compiler) is invisible to it.
- `security/known-bad-versions.tsv` lists `logback-classic` and `logback-core` 1.3.16 (the version `ktlint-cli` asks for): the offline check refuses a metadata that still trusts them, so dropping the component rule in `build.gradle.kts` is caught without the online audit. Two selftest cases prove it.
- No alert rules, promtool tests or RUNBOOK ship with this template; the other service modules now carry them. Not done in this pass.
- `--limit-modules` and `-XX:+DisableAttachMechanism` apply to the TEST JVMs only (`build.gradle.kts`, `tasks.test` and `architectureTest`). The runtime image's entrypoint does not set them.
