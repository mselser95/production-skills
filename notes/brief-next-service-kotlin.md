# Brief: prod-new/modules/service-kotlin (2026-12-07)

Read-only research. Siblings read: service-java (origin/b12/service-java, unfinished), lessons note (origin/goal/state
notes/brief-module-service.md, 95 lines, lessons 1-16 + 2nd..6th + ruby addendum). Not read line by line: service-dotnet/php/ruby/node
READMEs (budget); the shape below is taken from service-java, which already encodes their lessons. Implementers: diff against service-java first.

## 1. Pinned versions (verify each at pin time with the resolver; date of research 2026-12-07)
- JDK 25 LTS (Temurin, distroless java25 nonroot): same pins as service-java image.lock (reuse digests, re-resolve). Kotlin 2.4.x emits up to
  Java 26 bytecode (whatsnew24), so a JDK 25 toolchain with jvmTarget 25 is inside the supported range.
- Kotlin: recommend 2.4.21 (bug-fix line of the 2.4 tooling release; it is the version Gradle 9.9.x embeds and is tested by Gradle).
  2.5.0 went stable 2026-12-02 (five days old) and Gradle's compat table was only tested to 2.5.0-Beta1: do NOT pin it yet. Reversal: move to
  2.5.x after 2.5.20 (planned Mar 2027) once detekt/ktlint/pitest-kotlin all declare support. stdlib 2.4 support window ends 2027-12-03.
- Gradle 9.9.3 (same wrapper jar sha as java; WRAPPER_JAR_SHA256 in image.lock). Runs JVM 17..27.
- HTTP: JDK `com.sun.net.httpserver` (zero dependency), see section 6 and 8. Ktor 3.6.0 (Sept 2026) is the opt-in alternative.
- Coroutines: kotlinx-coroutines-core, version NOT verified (check Maven Central; pin exact). Only if the service uses suspend code; the template
  core is pure and synchronous, so default is NO coroutines dependency (smaller supply chain, removes a whole trap class). See 8.
- Test: JUnit 6.1.3 + jqwik 1.10.2 (java's pins; jqwik has a Kotlin module `jqwik-kotlin`, version/support NOT verified: else use kotlin.test + plain
  JUnit loops, or kotest-property). ArchUnit 1.5.1 (>=1.4.1 reads class files v69/Java 25; 1.5.0 adds Java 27). Fakes, not MockK (see 8).
- Format/lint: ktlint (CLI or a Gradle plugin; version NOT verified) OR ktfmt Gradle plugin (com.ncorti.ktfmt.gradle, 0.25/0.26 seen, unverified).
  detekt: only 2.0.0-alpha.x supports Kotlin 2.4 (alpha.4 2026-06-13, alpha.5 06-17); stable 1.x lags the compiler. Do NOT ship an alpha gate.
- Coverage: Kover (Kotlin/kotlinx-kover; JaCoCo engine selectable). Mutation: Pitest core + Arcmutate Kotlin plugin (commercial, see 8).
- SBOM: CycloneDX Gradle plugin (java uses it; reuse its pin). Audit: osv-scanner image from image.lock against both lockfiles.

## 2. Module layout (mirror service-java; Kotlin sources under src/*/kotlin)
```
prod-new/modules/service-kotlin/{PRACTICES.md,module.json,scripts/service-kotlin-check.sh,scripts/tests/service-kotlin-{selftest,neuter}.sh}
template/{Makefile,unit.mk,Dockerfile,image.lock,README.md,production.yaml,.editorconfig,.gitignore,.dockerignore}
template/{build.gradle.kts,settings.gradle.kts,gradle.properties,gradle.lockfile,settings-gradle.lockfile,buildscript-gradle.lockfile}
template/gradle/{libs.versions.toml,verification-metadata.xml,wrapper/*} template/{gradlew,gradlew.bat}
template/gates/{unit-check.sh,base-check.sh,in-jdk.sh}   template/.github/workflows/kotlin-unit.yml (placement "root")
template/observability/{emitted-metrics.yaml,spans.yaml}
template/src/main/kotlin/service/{core,orchestration,shell}/*.kt   (core: Decision,Event,Ledger,Outcome; orch: EventStore,LedgerService,Telemetry;
  shell: Config,HttpApi,Logs,Main,MemoryStore,Observability). Package-info has no Kotlin analogue: zone = package path, one package per file, equal to path.
template/src/test/kotlin/service/{architecture/{ArchitectureTest,CorePurity,PurityNegativeTest,TestPurity,TestPurityTest},core,orchestration,shell,archfixtures/**/Bad.kt}
template/src/test/resources/jqwik.properties (if jqwik)
```
module.json: copy java's, language "kotlin", placement for `src/**`, same exclude plus `**/.kotlin/**` (already there). Slots SERVICE, OWNER.
No Kotlin-multiplatform, no Java sources at all in the unit (a stray src/main/java must FAIL the closed-world check: mixed-language hides the
Java purity gaps and the Kotlin tooling skips it).

## 3. Gates: what each proves, the mutation that must turn it red (names follow java's Makefile)
| gate | proves | mutation -> RED |
|---|---|---|
| `preflight` (gates/unit-check.sh, hermetic, no docker) | closed file set, pins, locks, zones, image/workflow/Makefile pinned by sha256 | add any extra file / edit pinned infra / unpinned FROM |
| `lint` (format check + compileKotlin/compileTestKotlin with allWarningsAsErrors, explicitApi strict, `-Xjsr305=strict`, `extraWarnings`) | style + zero warnings + every public decl typed | add an unused variable; drop `public`; mis-format a line |
| `test` | behaviour + properties + shutdown + config | flip a core arithmetic sign (the canary does this on a private copy) |
| `architecture` (ArchUnit on bytecode, run FIRST, before contributor tests) | core purity allowlist, zone graph, main-purity, test-purity | plant each archfixtures/*/Bad.kt in the zone; neuter register |
| `mutation` (pitest + arcmutate-kotlin) | tests kill mutants; threshold with real margin | delete an assertion; lower margin check |
| `coverage` (Kover verify rule, line+branch minimum) | floor on coverage | delete a test class |
| `sbom`, `audit`, `image`, `offline-test`, `lock-write` | CycloneDX built; osv clean; image builds non-root; build works `--offline`; lock+verification regenerate | add an unlocked dep; corrupt a checksum in verification-metadata.xml |
Verdict plumbing is java's, verbatim: two Gradle invocations (architecture first on real home; tests second, unit read-only, throwaway home), XML copied
outside the unit, parent compares to the expected-test set parsed from sources, canary on a private copy with one fixed core edit (must go red).

## 4. The eight lessons (and the later ones) applied to Kotlin
1. RESOLVE names, allowlist: purity is judged on COMPILED bytecode where every call is a resolved owner+method (ArchUnit), not on source text. Kotlin
   source is full of un-importable sugar (`println`, `TODO()`, `check()`, `System` via aliases, `typealias`, `import x as y`, star imports) that a
   source scanner would miss; bytecode shows `kotlin/io/ConsoleKt.println`. Allowlist = core classes + `kotlin.*` pure subset (see 5) + java.lang/util/time
   pure subset as java's CorePurity. Source-level parsing is allowed only for the expected-test set (find `@Test`) and for build files.
2. Closed file set: tracked files must EQUAL a pinned list (build.gradle.kts, settings, version catalog, 3 lockfiles, verification-metadata.xml, wrapper,
   gradle.properties, .editorconfig, ktlint/detekt config, workflow). Extra `*.gradle.kts`, `buildSrc/`, `build-logic/`, `gradle/*.versions.toml`,
   `init.gradle*`, `.kotlin/`, `kotlin-js-store/`, `*.kts` script anywhere in src => FAIL. Every subproject discovered is checked; no hard-coded list.
3. Environment is configuration: GRADLE_OPTS, JAVA_TOOL_OPTIONS, JDK_JAVA_OPTIONS, ORG_GRADLE_PROJECT_*, KOTLIN_COMPILER_*, `kotlin.daemon.jvm.options`
   in gradle.properties: in-jdk.sh passes an allowlist via `env -i` (java's script does; extend with the Kotlin names) and a hostile env must stay red.
4. Pin infrastructure by sha256 (Makefile, unit.mk, Dockerfile, gates/*, workflow, root build files, lint config, image.lock); parse only dependency
   versions, lockfiles, sources. Base-ref check: workflow runs the BASE's check; PR may move only the pin table (java's base-check.sh).
5. Build outputs/generated markers are escapes: tracked file under build/ .gradle/ .kotlin/ fails; Kotlin has no generated-file header the compiler skips,
   but detekt/ktlint skip paths via `.editorconfig` `ktlint_ignore` / `// ktlint-disable` / `@file:Suppress`: strip comments+strings (Kotlin has
   raw strings `"""`, nested block comments `/* /* */ */`, `$` templates with nested quotes) THEN refuse every suppression spelling:
   `@Suppress`, `@file:Suppress`, `@SuppressWarnings`, `ktlint-disable`, `ktlint:disable`, `@Generated`, `@Ignore`, `@Disabled`, `-nowarn`, `-Xsuppress-warning`.
6. Verdict never from a file the test JVM writes: java's snapshot-outside-unit + XML copy + canary design applies unchanged (Kotlin tests run in the same JVM
   model). Test sources get an allowlist too (TestPurity on test bytecode): process, file, reflection (incl. kotlin-reflect, `::class.java.getDeclared*`),
   `System.exit`, `Runtime`, thread hooks, `ServiceLoader`, any path literal. Kotlin additions: `runBlocking{}` in tests allowed only via one pinned helper,
   `@Disabled`, `assumeTrue`, kotest/`xtest` skip markers, `@TestFactory` dynamic generation (java's `testfactory` fixture), `exitProcess`, `Runtime.addShutdownHook`.
7. Selftest runs the SHIPPED wrapper (`./gradlew` with its jar) clean rc 0 and broken rc 1; wrapper mutants (swallow rc, ignore dir arg) RED; neuter script
   registers each rule and makes it return nothing, expects selftest RED (java's neuter does this with a `fail()` anchor; copy the mechanism).
8. Run everything at least once (verify whole, audit, image, offline-test, lock-write); never-run is reported as never-run. Shutdown test holds a request in
   flight; config rejects drain > shutdown timeout; metrics via the maintained Micrometer Prometheus exporter, not hand-rendered. Author lists 10 own bypasses.
Later lessons that bite harder on Kotlin: closed world (item 2), ancestors (Gradle walks UP for `settings.gradle.kts`, `gradle.properties`, `init.d` in the
parent dir and in GRADLE_USER_HOME: ship a pinned stopper `settings.gradle.kts` and scan ancestors to the repo root; in-jdk.sh already refuses a Gradle home
with gradle.properties/init scripts); lock files: locked artifact group must match an allowlist (repin moves hashes, never origins); one package per file
equal to its path (a `.kt` file may declare ANY `package` regardless of path: enforce equality in preflight, else an outer-zone file defines a core class).

## 5. Kotlin-specific traps and the check that catches each
| trap | check |
|---|---|
| top-level funs/vals compile to `FooKt` classes; ArchUnit sees them as a class named by the file (TNG/ArchUnit #528: no Kotlin API) | zone rules by PACKAGE, never by class-name; the core allowlist must permit only listed `*Kt` classes; fixture `archfixtures/toplevel/Bad.kt` |
| `object` singleton / `companion object` => static `INSTANCE`/`Companion` field + mutable state | static-mutable rule extended: a non-`val`-immutable `INSTANCE` field is allowed only when the class has no non-final fields; `var` in object = fixture RED |
| `@JvmStatic`, `@JvmField`, `@JvmOverloads` change visible shape | allowlist forbids them in core; fixture |
| `inline`/`reified` functions are inlined into callers: purity of the CALLEE disappears from bytecode (stdlib `println`, `Clock.System` calls appear as the callee's own owner, fine) but a core `inline` fun calling impure code shows impure calls in the caller | check bytecode of core only after inlining (it is inlined at compile time, so it is judged where it lands): fixture where the shell-side inline is called from core |
| coroutines: suspend funs compile to state-machine classes `Foo$bar$1` with `Continuation` fields; `kotlinx/coroutines/*` owners | core forbids `kotlinx.coroutines.*` and `kotlin.coroutines.*` entirely (core is synchronous); orchestration/shell may use only the pinned subset; fixture `runBlocking`/`GlobalScope` |
| `kotlin-reflect`/`::class.java`/`javaClass.getDeclared*`/`Class.forName` | owners `kotlin/reflect/**`, `java/lang/reflect/**`, `java/lang/Class` forName/getDeclared* forbidden everywhere except none; ban dependency kotlin-reflect in catalog (preflight) |
| `kotlin.io.println/print/readLine`, `kotlin.system.exitProcess`, `kotlin.concurrent.thread`, `kotlin.random.Random`, `kotlin.time.Clock/TimeSource.Monotonic`, `kotlin.io.path.*` | allowlist (not denylist) of `kotlin.*` owners in core: collections, text, ranges, `Intrinsics`, `Result`; everything else RED; one fixture per family |
| lambdas/`when`-on-enum compile to `$WhenMappings`, `$$inlined`, synthetic classes `lambda$`; `invokedynamic` | allowlist must treat synthetic nested classes of an allowed class as that class; INDY allowed only for `LambdaMetafactory`/`StringConcatFactory` (fixture `invoke`) |
| data class `copy`/`componentN`, arrays in data classes (equals by identity: java's `recordarray` fixture) | rule: data class in core with `Array`/`IntArray` property RED; `equals` semantics test |
| Java interop nullability: platform types `String!` leak null | `-Xjsr305=strict` + `-Xjspecify-annotations=strict` (check flag name in compiler-reference), `-Xtype-enhancement-improvements-strict-mode`, boundary-only: shell wraps every Java return (`System.getenv`, `HttpExchange` getters, headers) in an explicit non-null parse; rule "no platform-type expression assigned to a public decl" is enforced by explicitApi + explicit return types; test with `getenv` unset |
| `lateinit`, `!!`, `as` unchecked cast, `TODO()`, `error()` | bytecode: `Intrinsics.checkNotNull*`/`NullPointerException` thrown from `!!`; source rule after strip: `!!` and `lateinit` banned in core+orchestration |
| public API leakage | `explicitApi()` strict + `-Xexplicit-api=strict`; core types `internal` not usable cross-zone (internal is public in bytecode, mangled names): zone rules judge bytecode so internal gives NO protection: do not rely on `internal` |
| `@Suppress` / `@OptIn(Experimental...)` / `-opt-in` | refuse in source after strip; `-opt-in` only via a pinned list in build file; experimental API usage fails |
| gradle: `kotlin("jvm")` plugin pulls kotlin-stdlib and `kotlin-compiler-embeddable` into buildscript classpath and `kotlin-build-tools-impl`; daemon JVM args | all in lockfiles + verification metadata; `kotlin.daemon.jvm.options` banned in gradle.properties; use `kotlin.compiler.execution.strategy=in-process` (pin) so the daemon does not outlive/escape the sandbox |
Coroutines rules for services that do use them (put in README, enforced by fixtures): structured concurrency only (no GlobalScope, no
`CoroutineScope(...)` outside Main); never block on `Dispatchers.Default`/`Main` (blocking calls go through one named `Dispatchers.IO` boundary);
`CancellationException` must be rethrown (catching `Exception`/`Throwable` swallows cancellation; check with a test that cancels mid-call and observes
cleanup); tracing context does not propagate across `launch` automatically: use the OTel Kotlin extension `asContextElement()` (artifact
opentelemetry-extension-kotlin, version NOT verified) or pass the Context explicitly; shutdown: cancel the scope, join with a timeout < drain.

## 6. Reuse verbatim from service-java vs what must differ
Verbatim (copy, change names only): gates/{in-jdk.sh,base-check.sh}; image.lock + Dockerfile (distroless java25 nonroot, `-cp /app/lib/*`, SerialGC,
ExitOnOutOfMemoryError, STOPSIGNAL SIGTERM; main class `service.shell.MainKt` if Main is top-level `fun main`, else `service.shell.Main` with `object`+@JvmStatic:
prefer a top-level `fun main` so there is no `object`); workflow shape (SHA-pinned uses, `workflow_call`, working-directory); gradle.properties
(daemon off, no cache, no parallel; the Error Prone `--add-exports` jvmargs are NOT needed, drop them); wrapper + sha pins; verification flow;
observability yaml + the ObservabilityContractTest; README structure and "Changing the unit" section; production.yaml (language: kotlin, test ids
`file::method` relative to src/test/kotlin/service, with `.kt`); selftest/neuter scaffolding (python3 -I helpers, RULES list, SELFTEST_ONLY).
Must differ: (a) Error Prone/NullAway/google-java-format/spotless-java => Kotlin compiler flags + ktlint or ktfmt (spotless can run ktlint/ktfmt
too: spotless is already pinned in java, reuse `spotlessCheck`, it avoids a second plugin); (b) `-Xlint:all -Werror` => `allWarningsAsErrors`+`extraWarnings`;
(c) `strip_java`/`java_files` lexer => a Kotlin lexer (raw strings, nested comments, templates, backtick identifiers like `` `test name with spaces` ``: java's
expected_tests() must parse `@Test fun \`name\``; method id with spaces is legal in Kotlin/JVM, so ids in production.yaml need a rule: forbid backticks, camelCase only);
(d) CorePurity/TestPurity rewritten for Kotlin owners (section 5); (e) JVM-only annotations: replace jspecify with Kotlin nullability; (f) pitest
via Arcmutate Kotlin plugin, `info.solidsoft.pitest` accepts `pitestVersion` + extra plugin dependency `pitest` configuration (unverified syntax);
(g) lockfile: kotlin plugin adds more buildscript configurations, so `lockAllConfigurations()` file set may include extra lockfile names (e.g.
for the `kotlinCompilerClasspath`, `kotlinBuildToolsApiClasspath` configurations): the closed-file-set must discover them, not hard-code three. Run
`--write-locks` once and see.
Guava note in java's build (GHSA fix forced) may or may not apply; re-run osv on the first lockfile and decide.

## 7. Task slices (each <= ~40 tool calls, disjoint files; dispatch in this order, 1 and 2 in parallel)
S1 Build skeleton: build.gradle.kts, settings, gradle.properties, libs.versions.toml, 3 lockfiles, verification-metadata.xml, wrapper, `.editorconfig`; goal:
   `./gradlew compileKotlin` green offline after one network resolve, locks and verification written. Needs docker disk; coordinate.
S2 Core + orchestration Kotlin sources (port of Ledger/Decision/Event/Outcome/LedgerService/EventStore/Telemetry), pure, no coroutines. Files: src/main/kotlin/service/{core,orchestration}.
S3 Shell: Config (single env reader), Main, HttpApi (JDK HttpServer, graceful shutdown, readiness during drain), Logs, MemoryStore, Observability.
S4 Tests: core/orchestration/shell tests (+ properties, ShutdownTest, ConfigTest, ObservabilityContractTest).
S5 Architecture: ArchitectureTest, CorePurity, TestPurity (+ their own tests), `archfixtures/**/Bad.kt` (one per rule in section 5, each proven RED).
S6 Preflight check script scripts/service-kotlin-check.sh (port java's 1439-line script: replace the lexer, file set, catalog parsing; keep fail()/RULES scaffolding).
   Split in two if over budget: S6a lexer+file set+lockfiles, S6b workflow/Makefile/Dockerfile/pins.
S7 Selftest + neuter (scripts/tests/*): cases per rule, wrapper mutants, canary, hostile-env case.
S8 Makefile/unit.mk/Dockerfile/image.lock/gates/unit-check.sh/workflow/README/PRACTICES.md/module.json/production.yaml/observability yaml.
S9 Verification run: `make verify`, `audit`, `image`, `offline-test`, `lock-write` once each, then ten self-authored bypass attempts reported.
Then review-local loop to OK, then PR; CI green on the pushed head.

## 8. Research findings and recommendations (with what reverses them)
- HTTP framework RECOMMENDATION: keep the JDK `com.sun.net.httpserver` as in service-java (zero extra dependency; java's ShutdownTest/readiness tests port
  as-is). Ktor 3.6.0 is the idiomatic Kotlin pick if the owner wants it, but adds Netty+coroutines+kotlinx-io, an engine with recent shutdown bugs (stop()
  aborted in-flight calls, KTOR-9690 fixed 3.5.2; 2x grace fixed 3.3.1), and a plugin ecosystem whose purity the allowlist must cover. Spring Boot: largest
  surface, reflection/classpath scanning by design (conflicts with lesson 4 "no reflection by name"), not for a pinned-purity template. http4k: small, pure
  functions `HttpHandler`, fine fit, but its modules/version not verified here. Reversal: owner wants Kotlin-idiomatic routing/serialization.
- Test stack: JUnit 6 + jqwik (java parity), fakes over MockK (MockK uses bytecode agents + reflection: collides with test-purity allowlist); kotest runs on
  JUnit platform but its DSL is dynamic (spec lambdas, no discoverable methods): breaks "expected tests parsed from files == passed in report". Use `@Test fun`.
- Coverage: Kover is the Kotlin-aware tool (filters generated Kotlin code); JaCoCo needs no extra plugin and Kover can use it as engine. Pick Kover with
  JaCoCo engine for branch accuracy? A single 2024 blog reports branch-coverage divergence; unverified. Decide by measuring on the template.
- Mutation: core Pitest on Kotlin yields many junk mutants (Pitest FAQ points to the Arcmutate Kotlin plugin). Arcmutate is a commercial plugin: owner
  question. Fallback: Pitest with `excludedMethods` + bytecode-only filters and a LOWER threshold with documented survivors (lesson 15: margin).
- Static analysis: no detekt gate (alpha only). Substitute: compiler warnings-as-errors + extraWarnings + explicitApi + ktlint/ktfmt + bytecode ArchUnit.
  Revisit when detekt 2.x is stable.
- Observability: java uses the OTel SDK API + Micrometer Prometheus (explicit, in-process). Keep; the OTel Java agent is a javaagent that rewrites bytecode and
  loads before the app: incompatible with the purity story and read-only image; reject. Context across coroutines needs the Kotlin extension (not verified).
- Container: distroless java25 nonroot (java parity); jlink not needed; read-only FS: `docker run --read-only --tmpfs /tmp` test in the image gate
  (java does the same? confirm in its README). Graceful shutdown: SIGTERM => readiness 503, drain, stop with timeout; `-XX:+ExitOnOutOfMemoryError`.
- Supply chain: Gradle dependency locking + verification-metadata (checksums for every artifact and plugin; PGP key verification is stronger but needs
  key allowlists: not verified here, java uses sha256 only). SBOM CycloneDX. osv-scanner on lockfiles.

## 9. Open questions for the owner
1. Ktor/http4k instead of the JDK server (section 8)? 2. Pay for Arcmutate Kotlin or accept Pitest junk mutants with a lower threshold? 3. Kotlin 2.4.21 now
(recommended) or wait/accept 2.5.0? 4. Coroutines in the template at all? 5. ktlint vs ktfmt (via spotless)? 6. Kover vs JaCoCo as the floor? 7. Is a stray
Java source tree allowed (mixed projects) or refused? 8. Backtick test names allowed? 9. PGP verification in addition to sha256?

## 10. Sources (all fetched 2026-12-07; summarised, not pasted) and NOT verified
- https://kotlinlang.org/docs/releases.html (2.5.0 stable 2026-12-02, 2.4.21 bug-fix, cadence, stdlib support windows)
- https://docs.gradle.org/current/userguide/compatibility.html (Gradle 9.9.3, JVM 17-27, Kotlin tested 2.0.0-2.5.0-Beta1, embedded 2.4.21)
- https://kotlinlang.org/docs/whatsnew24.html (Java 26 bytecode, context parameters stable, K1 removed)
- https://kotlinlang.org/docs/gradle-compiler-options.html (allWarningsAsErrors, extraWarnings, jvmDefault, freeCompilerArgs)
- https://pitest.org/faq/ (Kotlin via Arcmutate plugin) ; https://docs.konsist.lemonappdev.com/ (source-structure linter, near 1.0)
- https://github.com/TNG/ArchUnit/issues/528 (top-level funs seen as file classes) ; ArchUnit release notes via newreleases.io (1.4.1 = Java 25, 1.5.0 = Java 27)
- https://blog.jetbrains.com/ktor/2026/09/18/ktor-3-6-0-is-now-available/ ; newreleases.io ktor 3.5.2 (Netty shutdown fix) (search results only)
- https://detekt.dev/changelog-2.0.0/ (alpha.4/5 with Kotlin 2.4) ; plugins.gradle.org ktfmt plugin (versions inconsistent in results)
- Kover vs JaCoCo: kotlin.github.io/kotlinx-kover (search snippets only). Framework comparisons: informal blogs, conflicting numbers, ignore as evidence.
NOT verified: Gradle dependency-verification doc (fetch failed; the .md URL 404), kotlin-jvm Gradle plugin version, ktlint/ktfmt/Kover/Pitest/Arcmutate/
jqwik-kotlin/coroutines/OTel-Kotlin-extension versions and Kotlin 2.4 support, ktor.kotlinlang.org docs (DNS fail), Konsist bytecode behaviour,
exact flag names for jspecify/type-enhancement strictness, JDK 25 + Kotlin 2.4 jvmTarget=25 acceptance (inferred from "Java 26"), the other four siblings'
files (only java read in detail), java README facts about read-only-FS test, nothing was built or run.
