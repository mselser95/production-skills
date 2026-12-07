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
    jvmArgs("-XX:+EnableDynamicAgentLoading")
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
