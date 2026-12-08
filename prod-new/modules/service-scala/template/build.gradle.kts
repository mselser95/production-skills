// Build of this service. Versions live in gradle/libs.versions.toml (exact), every configuration is
// locked (gradle.lockfile) and every artifact is checksum-verified (gradle/verification-metadata.xml).

// The plugin classpath is locked too (buildscript-gradle.lockfile). Guava (pulled in by maven-core, which the
// CycloneDX plugin 3.6.1, its latest release, depends on) carries GHSA-xxph-c9ww-hj94 that `make audit` reports; the
// build classpath is forced to the fixed 33.7.2 (the catalog is not visible in this block). Drop it once a plugin release brings a fixed guava.
buildscript {
    configurations.classpath {
        resolutionStrategy.activateDependencyLocking()
        resolutionStrategy.eachDependency {
            if (requested.group == "com.google.guava" && requested.name == "guava") {
                useVersion("33.7.2-jre")
            }
        }
    }
}

plugins {
    scala
    application
    alias(libs.plugins.spotless)
    alias(libs.plugins.cyclonedx)
}

// The Scala 3 compiler's own classpath (scalaToolchainRuntimeClasspath) and Zinc's (zinc) are LOCKED and checksum-verified, and
// `make audit` scans them. At the pinned Scala 3.9.0 / Gradle 9.9.3 the compiler's metadata pulls jackson, jsoup and jline releases
// and Zinc pulls log4j 2.17.1, each with published advisories (osv-scanner, 2026-12-08). Each is raised to the fixed release by a
// resolution rule on those two configurations; the lock and the checksum file then hold the fixed versions. Drop an entry
// once a compiler or Gradle release brings a fixed one (the audit says when).
val toolFixes =
    mapOf(
        "com.fasterxml.jackson.core:jackson-core" to "2.18.11",
        "com.fasterxml.jackson.core:jackson-databind" to "2.18.11",
        "com.fasterxml.jackson.datatype:jackson-datatype-jsr310" to "2.18.11",
        "tools.jackson.core:jackson-core" to "3.1.7",
        "tools.jackson.core:jackson-databind" to "3.1.7",
        "tools.jackson.dataformat:jackson-dataformat-yaml" to "3.1.7",
        "org.jsoup:jsoup" to "1.23.2",
        "org.jline:jline-reader" to "4.3.1",
        "org.jline:jline-terminal" to "4.3.1",
        "org.jline:jline-terminal-jni" to "4.3.1",
        "org.jline:jline-native" to "4.3.1",
        "org.apache.logging.log4j:log4j-api" to "2.25.5",
        "org.apache.logging.log4j:log4j-core" to "2.25.5",
    )
configurations.configureEach {
    if (name == "scalaToolchainRuntimeClasspath" || name == "zinc") {
        resolutionStrategy.eachDependency {
            val fixed = toolFixes["${requested.group}:${requested.name}"]
            if (fixed != null) {
                useVersion(fixed)
            }
        }
    }
}

group = "service"
version = "0.1.0"

java {
    toolchain {
        languageVersion = JavaLanguageVersion.of(25)
    }
}

// The Scala 3 compiler, its sbt bridge and Zinc are resolved by the plugin from THIS version, in the configuration
// scalaToolchainRuntimeClasspath, which is locked and checksum-verified like every other.
scala {
    scalaVersion = libs.versions.scala.get()
}

application {
    mainClass = "service.shell.Main"
}

dependencyLocking {
    lockAllConfigurations()
}

dependencies {
    implementation(libs.scala3.library)

    testImplementation(libs.munit)
    testImplementation(libs.munit.scalacheck)
    testImplementation(libs.archunit)
}

// Zero warnings is the lint gate: any compiler warning fails the build. The flags are the whole policy (README, "Scala decisions").
tasks.withType<ScalaCompile>().configureEach {
    scalaCompileOptions.additionalParameters =
        listOf(
            "-Werror",
            "-deprecation",
            "-feature",
            "-unchecked",
            "-source:future",
            "-Yexplicit-nulls",
            "-language:strictEquality",
            "-Wunused:all",
            "-Wvalue-discard",
            "-Wnonunit-statement",
            "-Wimplausible-patterns",
            "-Wshadow:all",
            "-Wsafe-init",
        )
}

// Test code discards values on purpose (an `intercept` result, a mutable buffer's `+=`): the one flag the tests do not
// get is -Wnonunit-statement. Every other flag, -Werror included, applies to the tests too.
tasks.named<ScalaCompile>("compileTestScala") {
    scalaCompileOptions.additionalParameters = scalaCompileOptions.additionalParameters!!.filter { it != "-Wnonunit-statement" }
}

tasks.test {
    useJUnit()
    failOnNoDiscoveredTests = true
    // the architecture test has its own task (it imports every class once, which is the slow part)
    exclude("service/architecture/**")
    // The contributor-test JVM is a CLOSED WORLD (load-bearing: names are resolved here, not by a pattern):
    // only the modules below exist, so jdk.jshell, jdk.attach, jdk.jdi, java.compiler, jdk.compiler, java.management,
    // jdk.management.agent and java.instrument cannot be resolved by any code the tests run. The attach mechanism is off
    // and no agent can be loaded dynamically (no mockito, no jacoco in this build).
    jvmArgs(
        "--limit-modules=java.base,java.logging,java.net.http,jdk.httpserver,java.xml,java.naming,jdk.unsupported,jdk.crypto.ec",
        "-XX:+DisableAttachMechanism")
    testLogging { events("failed") ; exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL }
}

spotless {
    scala {
        target("src/**/*.scala")
        scalafmt(libs.versions.scalafmt.get()).configFile(".scalafmt.conf")
        endWithNewline()
    }
}

// The one entry point of the static layers: format check and compile (warnings are errors).
tasks.register("staticAnalysis") {
    group = "verification"
    dependsOn("spotlessCheck", "compileScala", "compileTestScala")
}

tasks.register("architectureTest", Test::class) {
    group = "verification"
    useJUnit()
    failOnNoDiscoveredTests = true
    testClassesDirs = sourceSets.test.get().output.classesDirs
    classpath = sourceSets.test.get().runtimeClasspath
    // the pinned rule classes need the full image (ArchUnit resolves JDK types), but no attach and no dynamic agents
    jvmArgs("-XX:+DisableAttachMechanism")
    // ONLY the pinned rule classes run here, by fully-qualified name (the gate checks this list): the rules judge the
    // compiled bytecode before any contributor test has run; a new class in service.architecture runs nowhere.
    filter {
        includeTestsMatching("service.architecture.ArchitectureSuite")
        includeTestsMatching("service.architecture.PurityNegativeSuite")
    }
}
