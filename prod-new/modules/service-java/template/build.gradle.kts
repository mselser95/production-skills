// Build of this service. Versions live in gradle/libs.versions.toml (exact), every configuration is
// locked (gradle.lockfile) and every artifact is checksum-verified (gradle/verification-metadata.xml).
import net.ltgt.gradle.errorprone.errorprone

// The plugin classpath is locked too (buildscript-gradle.lockfile). Guava 33.7.1 (pulled in by a plugin) carries
// GHSA-xxph-c9ww-hj94 that `make audit` reports; the build classpath is forced to the fixed 33.7.2.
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

// Spotless resolves google-java-format in a DETACHED configuration, which neither dependency locking nor a resolutionStrategy reaches, and the
// formatter's own metadata asks for guava 33.6.0-jre (GHSA-xxph-c9ww-hj94, fixed in 33.7.2). A component metadata rule is project-wide, so it
// moves the formatter's guava request to the fixed version; the annotation-processor configuration (locked) still resolves the higher 33.8.0.
project.dependencies.components.withModule("com.google.googlejavaformat:google-java-format") {
    allVariants {
        withDependencies {
            removeAll { it.group == "com.google.guava" && it.name == "guava" }
            add("com.google.guava:guava") { version { require("33.7.2-jre") } }
        }
    }
}

plugins {
    java
    application
    alias(libs.plugins.errorprone)
    alias(libs.plugins.spotless)
    alias(libs.plugins.pitest)
    alias(libs.plugins.cyclonedx)
}

group = "service"
version = "0.1.0"

java {
    toolchain { languageVersion = JavaLanguageVersion.of(25) }
}

application {
    mainClass = "service.shell.Main"
}

dependencyLocking {
    lockAllConfigurations()
}

dependencies {
    implementation(libs.otel.api)
    implementation(libs.otel.sdk)
    implementation(libs.otel.exporter.otlp)
    implementation(libs.micrometer.prometheus)
    implementation(libs.jspecify)

    errorprone(libs.errorprone.core)
    errorprone(libs.nullaway)

    testImplementation(libs.junit.jupiter)
    testImplementation(libs.jqwik)
    testImplementation(libs.archunit)
    testImplementation(libs.otel.sdk.testing)
    testRuntimeOnly(libs.junit.launcher)
}

tasks.withType<JavaCompile>().configureEach {
    options.release = 25
    options.compilerArgs.addAll(listOf("-Xlint:all,-try", "-Werror", "-parameters"))
    options.errorprone {
        // Static analysis is a gate: every Error Prone ERROR fails the build, and NullAway makes a
        // possible null dereference a compile error in this service's own packages.
        disableWarningsInGeneratedCode = true
        error("NullAway")
        option("NullAway:AnnotatedPackages", "service")
        option("NullAway:JSpecifyMode", "true")
    }
}

tasks.test {
    useJUnitPlatform()
    failOnNoDiscoveredTests = true
    // the architecture test has its own task (it imports every class once, which is the slow part)
    exclude("service/architecture/**")
    // The contributor-test JVM is a CLOSED WORLD (layer 1, load-bearing: names are resolved here, not by a pattern):
    // only the modules below exist, so jdk.jshell, jdk.attach, jdk.jdi, java.compiler, jdk.compiler, java.management,
    // jdk.management.agent and java.instrument cannot be resolved by any code the tests run. The attach mechanism is off
    // and no agent can be loaded dynamically (no -XX:+EnableDynamicAgentLoading: nothing shipped needs it; no mockito,
    // no jacoco in this build). Each module: java.base (always); java.logging (JUnit platform, OpenTelemetry and
    // micrometer log through java.util.logging); java.net.http (HttpClient in the tests); jdk.httpserver
    // (com.sun.net.httpserver in HttpApi); java.xml, java.naming, jdk.unsupported, jdk.crypto.ec are GUESSES (the
    // Gradle test worker / the OTLP exporter's HTTP stack): the next real run must confirm or shrink them.
    jvmArgs(
        "--limit-modules=java.base,java.logging,java.net.http,jdk.httpserver,java.xml,java.naming,jdk.unsupported,jdk.crypto.ec",
        "-XX:+DisableAttachMechanism")
    testLogging { events("failed") ; exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL }
}

spotless {
    java {
        target("src/**/*.java")
        googleJavaFormat(libs.versions.google.java.format.get())
        endWithNewline()
    }
}

pitest {
    pitestVersion = libs.versions.pitest.asProvider().get()
    junit5PluginVersion = libs.versions.pitest.junit5.get()
    targetClasses = setOf("service.core.*", "service.orchestration.*")
    targetTests = setOf("service.core.*", "service.orchestration.*")
    mutators = setOf("STRONGER")
    mutationThreshold = 85
    threads = 2
    timestampedReports = false
    outputFormats = setOf("XML", "HTML")
    verbose = false
}

// The one entry point of the static layers: format check, compile with Error Prone, architecture test.
tasks.register("staticAnalysis") {
    group = "verification"
    dependsOn("spotlessCheck", "compileJava", "compileTestJava")
}

tasks.register("architectureTest", Test::class) {
    group = "verification"
    useJUnitPlatform()
    failOnNoDiscoveredTests = true
    testClassesDirs = sourceSets.test.get().output.classesDirs
    classpath = sourceSets.test.get().runtimeClasspath
    // the pinned rule classes need the full image (ArchUnit resolves JDK types), but no attach and no dynamic agents
    jvmArgs("-XX:+DisableAttachMechanism")
    // ONLY the pinned rule classes run here, by fully-qualified name (the gate checks this list): the purity rules judge the
    // compiled test bytecode before any contributor test has run; a new class in service.architecture runs nowhere.
    filter {
        includeTestsMatching("service.architecture.ArchitectureTest")
        includeTestsMatching("service.architecture.CorePurity")
        includeTestsMatching("service.architecture.PurityNegativeTest")
        includeTestsMatching("service.architecture.TestPurity")
        includeTestsMatching("service.architecture.TestPurityTest")
    }
}
