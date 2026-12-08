package service.architecture

import com.tngtech.archunit.base.DescribedPredicate
import com.tngtech.archunit.core.domain.JavaAccess
import com.tngtech.archunit.core.domain.JavaAccess.Predicates.target
import com.tngtech.archunit.core.domain.JavaAccess.Predicates.targetOwner
import com.tngtech.archunit.core.domain.JavaClass
import com.tngtech.archunit.core.domain.JavaClass.Predicates.resideInAnyPackage
import com.tngtech.archunit.core.domain.JavaClass.Predicates.simpleName
import com.tngtech.archunit.core.domain.properties.HasName
import com.tngtech.archunit.lang.ArchRule
import com.tngtech.archunit.lang.syntax.ArchRuleDefinition.classes
import com.tngtech.archunit.lang.syntax.ArchRuleDefinition.noClasses

/**
 * What TEST code and MAIN code may do, as rules over bytecode (the text rule in the check is the early gate, this is
 * the one a string concatenation cannot get around). Calls are matched on the resolved target, so
 * `Class.forName("java.lang.Sys" + "tem")` is a call to Class.forName whatever the string is. The allowlist covers
 * every type the code depends on; the call rules cover what an allowed type can still do (System.exit, Files writes,
 * reflection, method handles). Kotlin adds owners that source text hides: `kotlin.io` (println, readText, File
 * extensions), `kotlin.system.exitProcess`, `kotlin.concurrent`, `kotlin.reflect` and `kotlin.coroutines` are all
 * outside the list, so `println`, `exitProcess` and `runBlocking` are refused by name resolution, not by a pattern.
 */
object TestPurity {
    private val JAVA_LANG_DENIED =
        setOf(
            "Runtime",
            "Process",
            "ProcessBuilder",
            "ProcessHandle",
            "ClassLoader",
            "SecurityManager",
            "Compiler",
            "Module",
            "ModuleLayer",
            "StackWalker",
            "ScopedValue",
        )
    private val INVOKE_BOOTSTRAP =
        setOf(
            "StringConcatFactory",
            "LambdaMetafactory",
            "MethodHandles",
            "MethodHandle",
            "MethodType",
            "CallSite",
        )
    private val JAVA_IO_TYPES =
        setOf(
            "ByteArrayOutputStream",
            "ByteArrayInputStream",
            "IOException",
            "UncheckedIOException",
            "Serializable",
            "Closeable",
            "Flushable",
            "StringWriter",
            "StringReader",
            "PrintStream",
            "InputStream",
            "OutputStream",
        )
    private val JAVA_UTIL_DENIED =
        setOf(
            "ServiceLoader",
            "Scanner",
            "Formatter",
            "Formattable",
            "ResourceBundle",
            "PropertyResourceBundle",
            "ListResourceBundle",
        )
    private val JUNIT_TYPES = setOf("Test", "Assertions", "DisplayName", "BeforeEach", "AfterEach", "Nested")
    private val JAVA_NET_TYPES = setOf("URI", "URLEncoder", "URLDecoder", "InetSocketAddress", "InetAddress")
    private val HTTP_TYPES = setOf("HttpClient", "HttpHeaders", "HttpRequest", "HttpResponse")
    private val PRIMITIVES = setOf("void", "long", "int", "boolean", "byte", "short", "char", "float", "double")
    private val JQWIK =
        setOf(
            "Property",
            "ForAll",
            "Provide",
            "Arbitraries",
            "Arbitrary",
            "Example",
            "Combinators",
            "AfterFailureMode",
            "EdgeCasesMode",
            "FixedSeedMode",
            "GenerationMode",
            "ShrinkingMode",
            "ArbitrarySupplier",
        )

    // The nullability annotations the Kotlin compiler writes on every field and parameter.
    private val NULLABILITY = setOf("NotNull", "Nullable")

    // Whole packages only where every type in them is pure value code or an in-memory library.
    private val PURE_PACKAGES =
        listOf(
            "java.time",
            "java.math",
            "java.util.regex",
            "java.util.function",
            "java.util.stream",
            "java.util.concurrent",
            "java.nio.charset",
            "java.lang.annotation",
            "java.lang.runtime",
            "org.junit.jupiter.api.function",
            "net.jqwik.api.constraints",
            "net.jqwik.api.arbitraries",
            "io.opentelemetry.api",
            "io.opentelemetry.context",
            "io.opentelemetry.sdk",
            "io.micrometer",
            "io.prometheus",
        )

    // The Kotlin runtime packages whose every type is a pure value, an in-memory collection or a compiler support
    // class. kotlin.io (except the Closeable helper `use` needs), kotlin.system, kotlin.concurrent, kotlin.random,
    // kotlin.time, kotlin.reflect, kotlin.coroutines and kotlin.jvm.JvmClassMappingKt are NOT here.
    private val KOTLIN_PACKAGES =
        setOf(
            "kotlin",
            "kotlin.collections",
            "kotlin.collections.builders",
            "kotlin.text",
            "kotlin.ranges",
            "kotlin.enums",
            "kotlin.comparisons",
            "kotlin.sequences",
            "kotlin.jvm.functions",
            "kotlin.jvm.internal",
        )
    private val KOTLIN_DENIED = setOf("NotImplementedError", "Reflection", "ClassReference", "PropertyReference")
    private val KOTLIN_EXACT = setOf("kotlin.io.CloseableKt", "kotlin.jdk7.AutoCloseableKt")

    // The pinned rule classes: the only test classes that may use ArchUnit's own API.
    private val RULE_CLASSES =
        setOf(
            "service.architecture.ArchitectureTest",
            "service.architecture.CorePurity",
            "service.architecture.PurityNegativeTest",
            "service.architecture.TestPurity",
            "service.architecture.TestPurityTest",
        )

    // The one test that reads a file (the observability registry), by fully-qualified name.
    private const val REGISTRY_READER = "service.shell.ObservabilityContractTest"

    // The one main class that may halt the JVM (the drain watchdog): the file-level class of Main.kt.
    private const val PINNED_MAIN = "service.shell.MainKt"

    private fun outer(c: JavaClass): String {
        val rest = c.name.substring(if (c.packageName.isEmpty()) 0 else c.packageName.length + 1)
        return rest.substringBefore('$')
    }

    private fun outerName(c: JavaClass): String = c.name.substringBefore('$')

    fun isRuleClass(c: JavaClass): Boolean = outerName(c) in RULE_CLASSES

    fun isRegistryReader(c: JavaClass): Boolean = outerName(c) == REGISTRY_READER

    private fun kotlinAllowed(
        pkg: String,
        outer: String,
        fullOuter: String,
    ): Boolean =
        fullOuter in KOTLIN_EXACT ||
            (pkg in KOTLIN_PACKAGES && KOTLIN_DENIED.none { outer.startsWith(it) })

    private fun underAny(
        pkg: String,
        roots: Iterable<String>,
    ): Boolean = roots.any { pkg == it || pkg.startsWith("$it.") }

    fun allowed(c: JavaClass): Boolean {
        if (c.isArray) {
            return allowed(c.baseComponentType)
        }
        if (c.name in PRIMITIVES) {
            return true
        }
        val pkg = c.packageName
        val outer = outer(c)
        if (pkg == "service" || pkg.startsWith("service.")) {
            return true
        }
        if (pkg.startsWith("kotlin")) {
            return kotlinAllowed(pkg, outer, "$pkg.$outer")
        }
        return when (pkg) {
            "org.jetbrains.annotations" -> outer in NULLABILITY
            "java.lang" -> outer !in JAVA_LANG_DENIED
            "java.lang.invoke" -> outer in INVOKE_BOOTSTRAP
            "java.io" -> outer in JAVA_IO_TYPES
            "java.nio" -> true
            "java.nio.file" -> outer == "Path" || outer == "Files"
            "java.net" -> outer in JAVA_NET_TYPES
            "java.net.http" -> outer in HTTP_TYPES
            "java.util" -> outer !in JAVA_UTIL_DENIED
            "java.util.concurrent.atomic", "java.util.concurrent.locks" -> true
            "org.junit.jupiter.api" -> outer in JUNIT_TYPES
            "net.jqwik.api" -> outer in JQWIK
            else -> underAny(pkg, PURE_PACKAGES)
        }
    }

    // The only java.io / java.net types the shipped main code depends on (Logs wraps System.out, HttpApi writes the
    // response body, Config binds a socket).
    private val MAIN_IO_ALLOWED =
        setOf(
            "java.io.IOException",
            "java.io.UncheckedIOException",
            "java.io.OutputStream",
            "java.io.PrintStream",
            "java.io.Closeable",
            "java.net.InetSocketAddress",
            "java.net.URI",
        )

    // Everything else main code may depend on, by package PREFIX. A package that is not here is refused: this is an
    // allowlist, so a JDK module added tomorrow (jdk.jshell, jdk.attach, java.management, ...) is closed to main code
    // without anyone having to name it.
    private val MAIN_PACKAGES =
        listOf(
            "java.time",
            "java.math",
            "java.util.regex",
            "java.util.function",
            "java.util.stream",
            "java.util.concurrent",
            "java.nio.charset",
            "java.lang.annotation",
            "java.lang.runtime",
            "io.opentelemetry.api",
            "io.opentelemetry.context",
            "io.opentelemetry.sdk.trace",
            "io.opentelemetry.exporter.otlp.trace",
            "io.micrometer.core.instrument",
            "io.micrometer.prometheusmetrics",
            "io.prometheus.metrics.core.metrics",
            "io.prometheus.metrics.model",
        )

    // Exactly these packages (no sub-package: com.sun.net.httpserver.spi is a service-loader seam).
    private val MAIN_EXACT_PACKAGES = setOf("com.sun.net.httpserver", "io.opentelemetry.sdk")
    private val MAIN_UTIL_DENIED = JAVA_UTIL_DENIED + "Properties"

    private fun isMain(c: JavaClass): Boolean = outerName(c) == PINNED_MAIN

    /**
     * The closed world of main code. java.lang minus the denied types (Runtime only for the pinned Main), java.util
     * minus its file, spi and formatting types, the named I/O types, the Kotlin runtime packages above and the listed
     * packages; every other package (every jdk.*, sun.*, javax.*, java.lang.foreign / reflect / invoke / instrument /
     * management, java.sql, kotlin.io, kotlin.system, kotlin.coroutines ...) is refused by default.
     */
    fun mainAllowed(
        c: JavaClass,
        pinnedMain: Boolean,
    ): Boolean {
        if (c.isArray) {
            return mainAllowed(c.baseComponentType, pinnedMain)
        }
        if (c.name in PRIMITIVES) {
            return true
        }
        val pkg = c.packageName
        val outer = outer(c)
        if (pkg == "service" || pkg.startsWith("service.") || pkg in MAIN_EXACT_PACKAGES) {
            return true
        }
        if (pkg.startsWith("kotlin")) {
            return kotlinAllowed(pkg, outer, "$pkg.$outer")
        }
        return when (pkg) {
            "org.jetbrains.annotations" -> outer in NULLABILITY
            "java.lang" -> outer !in JAVA_LANG_DENIED || (pinnedMain && outer == "Runtime")
            "java.io", "java.net" -> outerName(c) in MAIN_IO_ALLOWED
            "java.util" -> outer !in MAIN_UTIL_DENIED
            else -> underAny(pkg, MAIN_PACKAGES)
        }
    }

    private fun pinned(): DescribedPredicate<JavaClass> = DescribedPredicate.describe("the pinned Main") { isMain(it) }

    fun mainRules(scope: String): List<ArchRule> =
        listOf(
            classes()
                .that()
                .resideInAPackage(scope)
                .and(DescribedPredicate.not(pinned()))
                .should()
                .onlyDependOnClassesThat(
                    DescribedPredicate.describe("on the main-code allowlist") { mainAllowed(it, false) },
                ).`as`("main code depends only on the main-code allowlist")
                .allowEmptyShould(true),
            classes()
                .that()
                .resideInAPackage(scope)
                .and(pinned())
                .should()
                .onlyDependOnClassesThat(
                    DescribedPredicate.describe("on the main-code allowlist (Runtime too)") { mainAllowed(it, true) },
                ).`as`("the pinned Main depends only on the main-code allowlist")
                .allowEmptyShould(true),
            noClasses()
                .that()
                .resideInAPackage(scope)
                .should()
                .callConstructorWhere(targetOwner(simpleName("PrintStream")))
                .`as`("main code builds no PrintStream (it can name a file)"),
            noClasses()
                .that()
                .resideInAPackage(scope)
                .should()
                .dependOnClassesThat(
                    resideInAnyPackage("java.lang.reflect..", "java.lang.invoke..", "java.lang.instrument..", "sun..")
                        .or(simpleName("ClassLoader"))
                        .or(simpleName("Unsafe")),
                ).`as`("main code uses no reflection, class loader or instrumentation"),
            noClasses()
                .that()
                .resideInAPackage(scope)
                .should()
                .callMethodWhere(
                    targetOwner(simpleName("System"))
                        .and(target(HasName.Predicates.nameMatching("set.*|load.*|clearProperty")))
                        .or(
                            targetOwner(simpleName("Class")).and(
                                target(
                                    HasName.Predicates.nameMatching(
                                        "forName|getMethod.*|getDeclared.*|getField.*|getConstructor.*|newInstance|" +
                                            "getClassLoader|getResource.*|getProtectionDomain",
                                    ),
                                ),
                            ),
                        ),
                ).`as`("main code rewires no system state and loads no class by name"),
            noClasses()
                .that()
                .resideInAPackage(scope)
                .should()
                .dependOnClassesThat(
                    simpleName("FileOutputStream")
                        .or(simpleName("FileWriter"))
                        .or(simpleName("RandomAccessFile"))
                        .or(simpleName("FileChannel"))
                        .or(simpleName("ProcessBuilder"))
                        .or(simpleName("Process")),
                ).`as`("main code opens no file for writing and spawns no process"),
            noClasses()
                .that()
                .resideInAPackage(scope)
                .should()
                .callMethodWhere(
                    targetOwner(simpleName("Files"))
                        .and(
                            DescribedPredicate.describe<JavaAccess<*>>("a Files method that writes") {
                                it.target.name.matches(
                                    Regex("write.*|newOutputStream|newBufferedWriter|copy|move|delete.*|create.*"),
                                )
                            },
                        ).or(targetOwner(simpleName("System")).and(target(HasName.Predicates.nameMatching("exit"))))
                        .or(
                            targetOwner(simpleName("Runtime"))
                                .and(target(HasName.Predicates.nameMatching("exec|exit"))),
                        ),
                ).`as`("main code writes no file and never exits the JVM"),
            noClasses()
                .that()
                .resideInAPackage(scope)
                .and(DescribedPredicate.not(pinned()))
                .should()
                .accessFieldWhere(
                    targetOwner(simpleName("System")).and(target(HasName.Predicates.nameMatching("out|err|in"))),
                ).`as`("main code touches the standard streams only in the pinned Main (println is System.out)"),
            noClasses()
                .that()
                .resideInAPackage(scope)
                .and(DescribedPredicate.not(pinned()))
                .should()
                .callMethodWhere(
                    targetOwner(simpleName("Runtime"))
                        .and(target(HasName.Predicates.nameMatching("halt|addShutdownHook|removeShutdownHook"))),
                ).`as`("main code halts the JVM and registers shutdown hooks only in the pinned Main"),
        )

    private fun registryReader(): DescribedPredicate<JavaClass> =
        DescribedPredicate.describe("the registry reader") { isRegistryReader(it) }

    fun rules(scope: String): List<ArchRule> {
        val allowedDependency = DescribedPredicate.describe<JavaClass>("on the allowlist for test code") { allowed(it) }
        val systemNames =
            "exit|setSecurityManager|load|loadLibrary|setProperty|clearProperty|getProperty|getenv|" +
                "getProperties|console|setProperties|setOut|setErr|setIn"
        val reflectionNames =
            "forName|newInstance|getMethod.*|getDeclared.*|getField.*|getConstructor.*|" +
                "getClassLoader|getResource.*|getModule"
        return listOf(
            noClasses()
                .that()
                .resideInAPackage(scope)
                .should()
                .callMethodWhere(
                    targetOwner(simpleName("System"))
                        .and(target(HasName.Predicates.nameMatching(systemNames)))
                        .or(targetOwner(simpleName("Runtime"))),
                ).`as`("tests never exit or halt the JVM"),
            noClasses()
                .that()
                .resideInAPackage(scope)
                .should()
                .callMethodWhere(
                    targetOwner(resideInAnyPackage("java.lang.reflect..", "java.lang.invoke.."))
                        .or(targetOwner(simpleName("ClassLoader")))
                        .or(
                            targetOwner(simpleName("Class"))
                                .and(target(HasName.Predicates.nameMatching(reflectionNames))),
                        ),
                ).`as`("tests use no reflection or method handles"),
            noClasses()
                .that()
                .resideInAPackage(scope)
                .should()
                .dependOnClassesThat(
                    resideInAnyPackage("org.opentest4j..").or(simpleName("Assumptions")).or(simpleName("Assume")),
                ).`as`("tests raise no abort or skip"),
            noClasses()
                .that()
                .resideInAPackage(scope)
                .should()
                .callMethodWhere(
                    targetOwner(simpleName("Files")).and(
                        DescribedPredicate.describe<JavaAccess<*>>("a Files method that writes") {
                            !it.target.name.matches(
                                Regex(
                                    "readString|readAllLines|readAllBytes|exists|isRegularFile|isDirectory|lines|" +
                                        "list|" +
                                        "size|newBufferedReader|isReadable|notExists",
                                ),
                            )
                        },
                    ),
                ).`as`("tests write no files"),
            noClasses()
                .that()
                .resideInAPackage(scope)
                .should()
                .dependOnClassesThat(
                    simpleName("Process").or(simpleName("ProcessBuilder")).or(simpleName("ProcessHandle")),
                ).`as`("tests start no process"),
            noClasses()
                .that()
                .resideInAPackage(scope)
                .should()
                .accessTargetWhere(
                    DescribedPredicate.describe<JavaAccess<*>>("a call of, or reference to, a method named main") {
                        it.target.name == "main"
                    },
                ).`as`("tests call no main method: it can install a shutdown path"),
            noClasses()
                .that()
                .resideInAPackage(scope)
                .and(DescribedPredicate.not(registryReader()))
                .should()
                .callMethodWhere(targetOwner(simpleName("Files")))
                .`as`("tests read no file but the observability registry"),
            noClasses()
                .that()
                .resideInAPackage(scope)
                .should()
                .accessFieldWhere(
                    targetOwner(simpleName("System")).and(target(HasName.Predicates.nameMatching("out|err|in"))),
                ).`as`("tests touch no process-wide state: no standard streams"),
            noClasses()
                .that()
                .resideInAPackage(scope)
                .should()
                .callMethodWhere(
                    targetOwner(simpleName("Thread")).and(
                        target(
                            HasName.Predicates.nameMatching(
                                "setDefaultUncaughtExceptionHandler|getAllStackTraces|getStackTrace|" +
                                    "setContextClassLoader|getContextClassLoader",
                            ),
                        ),
                    ),
                ).`as`("tests touch no process-wide state: no thread hooks"),
            classes()
                .that()
                .resideInAPackage(scope)
                .and(DescribedPredicate.not(DescribedPredicate.describe("a pinned rule class") { isRuleClass(it) }))
                .should()
                .onlyDependOnClassesThat(allowedDependency)
                .`as`("tests depend only on the allowlist"),
        )
    }
}
