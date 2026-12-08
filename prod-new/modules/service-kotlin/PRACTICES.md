# Practices: the Kotlin service template (service-kotlin)

Research notes behind the choices in `template/`, checked on 2026-12-07 against Maven Central metadata and the
Gradle and Kotlin release pages. Each choice states what would reverse it. The JDK, Gradle, locking, verification
and wrapper choices are the ones of `service-java` and are not repeated: read its PRACTICES.md first, this file
holds what differs.

## Kotlin 2.4.21, not 2.5.0

- 2.4.21 is the bug-fix release of the 2.4 line and the Kotlin version Gradle 9.9.3 embeds. It emits JVM 25
  bytecode (`jvmTarget = JVM_25`, pinned in the build file and checked), so a JDK 25 toolchain is inside the
  supported range.
- 2.5.0 went stable on 2026-12-02. Gradle's compatibility table was tested up to a 2.5.0 beta only.
  Reversal: move to 2.5.x once a patch release exists and ktlint (the lint gate) and ArchUnit still pass on it.

## Language rules as compiler options, not as a second tool

- `allWarningsAsErrors = true` and `extraWarnings = true`: a warning is a build failure, so the unused variable,
  the deprecated call and the always-true condition cannot accumulate.
- `-Xjsr305=strict` and `-Xjspecify-annotations=strict`: a Java nullability annotation (the JDK's HTTP server and
  the vendor libraries carry them) is an error in Kotlin, not a platform type that silently admits null.
- Explicit API mode is OFF. It exists to protect the public surface of a LIBRARY; this is an application whose only
  public surface is its HTTP routes. With it on, every public declaration of the template needs a visibility
  modifier and a return type, which is noise for a service. A library built from this template turns it on.
- No `kotlin-reflect` (refused in the catalog), no `kotlinx-coroutines` by default, no mocking library.

## Lint gate: ktlint through Spotless, not detekt

- ktlint 1.8.0 runs as the Spotless `kotlin { ktlint(...) }` step, so the format check and the style rules are one
  `spotlessCheck` and `make fmt` fixes them. Spotless was already the formatter of the Java template.
- detekt: the stable 1.x line lags the Kotlin compiler and the 2.0 line was still alpha when this was written, so a
  detekt gate would be an alpha dependency in a gate. Compiler warnings as errors plus the bytecode rules below
  cover the same ground for this template's size. Reversal: add detekt when 2.x is stable and declares Kotlin 2.4+.

## Bytecode, not source text, judges purity

Kotlin source is full of calls with no import: `println`, `TODO()`, `check()`, `exitProcess`, top-level functions
that compile to `FooKt` classes, `import x as y`, star imports. A source scanner misses them; the class file names
every call target. So `CorePurity` and `TestPurity` are ArchUnit allowlists over bytecode (the same design as the
Java template), and the text rules in `scripts/service-kotlin-check.sh` are only the early gate. Kotlin-specific
rules, each with a planted fixture that must turn the rule red: `kotlin.io`, `kotlin.system`, `kotlin.concurrent`,
`kotlin.random`, `kotlin.time`, `kotlin.reflect` and `kotlin.coroutines` owners are outside the allowlist; a top-level
or object `var` is static mutable state; `@JvmStatic` and friends change the visible shape and are refused; a class
holding an `IntArray` has identity equality.

## Coroutines: not in the template, rules for when a service adds them

The template's core is synchronous and the HTTP server runs one virtual thread per request, so there is nothing a
coroutine would improve and a whole class of mistakes (a swallowed `CancellationException`, `GlobalScope`, blocking
the default dispatcher) never starts. A service that adds `kotlinx-coroutines` adds the dependency to the catalog
with the others and follows these rules: structured concurrency only (a scope that is cancelled and joined in
shutdown, never `GlobalScope`, no scope constructed outside the composition root); cancellation propagates (a
`catch (e: Exception)` rethrows `CancellationException`); a blocking call runs on one named bounded dispatcher,
never on `Default`; the OpenTelemetry context does not cross `launch` by itself and must be carried explicitly.
The check refuses `GlobalScope`, `runBlocking` and `kotlinx.coroutines` in the template's main code, so a service that
adopts coroutines changes the check on purpose, in a reviewed change. Reversal: a service with fan-out per request.

### What virtual threads without coroutines give up

There is no structured cancellation. A request's work is a plain call chain on one virtual thread: when the client
disconnects or a timeout fires, nothing cancels it, the handler runs to its end and its result is dropped. For this
template (a bounded in-memory ledger, no downstream call) that is harmless; the cost appears when a handler fans out
to several downstream calls or holds a slow one. Add coroutines when (a) a request fans out and the siblings must be
cancelled when one fails, or (b) a timeout or a client disconnect must stop work already started. Until then a
downstream call needs its own client-side timeout, and the drain timeout (`SVC_SHUTDOWN_MILLIS`) is the only bound on
in-flight work at shutdown.

## HTTP: the JDK server, not Ktor

`com.sun.net.httpserver` is part of the JDK (zero dependencies) and already has the graceful-shutdown and readiness
behaviour the tests pin. Ktor would add Netty, coroutines and a plugin ecosystem the purity allowlist would have to
cover, for no capability the template uses. Reversal: the owner wants Kotlin-idiomatic routing or serialization.

## Serialization: none in the template

The surface is a text protocol (`ok\n`, query parameters, Prometheus text), so there is no serialization library.
When a service needs JSON, `kotlinx.serialization` is preferred over a reflection-based mapper: it is generated at
compile time by a compiler plugin, so the rule "no reflection by name" stays true and the allowlist stays closed; a
reflective mapper would need `kotlin-reflect` and `java.lang.reflect`, both refused.

## Mutation testing and coverage: not claimed

Pitest on Kotlin generates many equivalent and compiler-artifact mutants (null-check intrinsics, `when` tables)
unless the commercial Arcmutate Kotlin plugin is used; the template ships no licence-bound tool, and a threshold
measured on junk mutants would be a number without meaning. Coverage (Kover) is not gated either. What proves
behaviour is the unit and property tests, the shutdown test and the canary. Reversal: a measured Pitest run on the
template with a documented survivor list, or the owner buys the plugin.
