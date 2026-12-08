// Build of this service. Versions live in gradle/libs.versions.toml (exact), every configuration is
// locked (gradle.lockfile) and every artifact is checksum-verified (gradle/verification-metadata.xml).
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

// The plugin classpath is locked too (buildscript-gradle.lockfile). Guava 33.7.1 (pulled in by maven-core, which the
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

// Spotless resolves the ktlint CLI in a DETACHED configuration, which neither dependency locking nor a resolutionStrategy reaches, and the CLI's own
// metadata asks for logback 1.3.16 (GHSA-jhq6-gfmj-v8fx, GHSA-p47f-322f-whfh, GHSA-qqpg-mvqg-649v, fixed in 1.5.34). A component metadata rule is
// project-wide, so it moves the CLI's logback request to the fixed version (logback-core follows logback-classic). Drop it once ktlint ships a fixed logback.
project.dependencies.components.withModule("com.pinterest.ktlint:ktlint-cli") {
    allVariants {
        withDependencies {
            removeAll { it.group == "ch.qos.logback" }
            add("ch.qos.logback:logback-classic") { version { require("1.5.34") } }
        }
    }
}

plugins {
    alias(libs.plugins.kotlin.jvm)
    application
    alias(libs.plugins.spotless)
    alias(libs.plugins.cyclonedx)
}

group = "service"
version = "0.1.0"

kotlin {
    jvmToolchain(25)
    // An application, not a library: explicit API mode stays OFF (README, "Kotlin decisions").
    compilerOptions {
        jvmTarget = JvmTarget.JVM_25
        // Zero warnings is the lint gate: any compiler warning fails the build.
        allWarningsAsErrors = true
        extraWarnings = true
        // Platform types: a Java annotation (JSR-305, JSpecify) is enforced as a Kotlin nullability, not a warning.
        freeCompilerArgs.addAll("-Xjsr305=strict", "-Xjspecify-annotations=strict")
    }
}

application {
    mainClass = "service.shell.MainKt"
}

dependencyLocking {
    lockAllConfigurations()
}

dependencies {
    implementation(libs.otel.api)
    implementation(libs.otel.sdk)
    implementation(libs.otel.exporter.otlp)
    implementation(libs.micrometer.prometheus)

    testImplementation(libs.junit.jupiter)
    testImplementation(libs.jqwik)
    testImplementation(libs.archunit)
    testImplementation(libs.otel.sdk.testing)
    testRuntimeOnly(libs.junit.launcher)
}

tasks.test {
    useJUnitPlatform()
    failOnNoDiscoveredTests = true
    // the architecture test has its own task (it imports every class once, which is the slow part)
    exclude("service/architecture/**")
    // The contributor-test JVM is a CLOSED WORLD (load-bearing: names are resolved here, not by a pattern):
    // only the modules below exist, so jdk.jshell, jdk.attach, jdk.jdi, java.compiler, jdk.compiler, java.management,
    // jdk.management.agent and java.instrument cannot be resolved by any code the tests run. The attach mechanism is off
    // and no agent can be loaded dynamically (no mockk, no mockito, no jacoco in this build).
    jvmArgs(
        "--limit-modules=java.base,java.logging,java.net.http,jdk.httpserver,java.xml,java.naming,jdk.unsupported,jdk.crypto.ec",
        "-XX:+DisableAttachMechanism")
    testLogging { events("failed") ; exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL }
}

spotless {
    kotlin {
        target("src/**/*.kt")
        ktlint(libs.versions.ktlint.get())
        endWithNewline()
    }
}

// The one entry point of the static layers: format check and compile (warnings are errors).
tasks.register("staticAnalysis") {
    group = "verification"
    dependsOn("spotlessCheck", "compileKotlin", "compileTestKotlin")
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
