# Practices: the Scala service template (service-scala)

The design choices and their reversal triggers are in `template/README.md`, section "Scala decisions, with their reasons", and the supply-chain wiring is the one of `service-java` and `service-kotlin` (read the Java module PRACTICES.md first). Checked on 2026-12-08 against Maven Central metadata and scala-lang.org release notes.

## Why Gradle and not sbt

See the README. The deciding fact: dependency locking, checksum verification with the metadata file, the known-bad floor, the audit over locks plus the metadata-derived list and the offline `--network none` builds are all Gradle features proven in two siblings; sbt has no equivalent of the verification metadata. Reversal: a team that needs cross-building or the sbt plugin ecosystem forks this module and gives up those gates, or adds an sbt lock plugin and its own verification; that is a different module.

## Scala 3.9.0

The LTS line opened 2026-09-03 (3.9.0); 3.3.9 (the previous LTS) was released 2026-12-08. 3.10 is the Next line. Gradle 9.9.3 resolves the compiler from `scala { scalaVersion }` in the locked `scalaToolchainRuntimeClasspath`. Reversal: 3.9.x patch when released; 3.3 LTS only for a library that must be consumed by 3.3 projects.

## Not a framework

The JDK HTTP server and hand-written trace-context, metrics and log writers keep the runtime classpath to `scala3-library_3`. Reversal: real routing or a client library.
