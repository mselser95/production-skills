package service.architecture;

import static com.tngtech.archunit.core.domain.JavaAccess.Predicates.target;
import static com.tngtech.archunit.core.domain.JavaAccess.Predicates.targetOwner;
import static com.tngtech.archunit.core.domain.JavaClass.Predicates.resideInAnyPackage;
import static com.tngtech.archunit.core.domain.JavaClass.Predicates.simpleName;
import static com.tngtech.archunit.lang.syntax.ArchRuleDefinition.classes;
import static com.tngtech.archunit.lang.syntax.ArchRuleDefinition.noClasses;

import com.tngtech.archunit.base.DescribedPredicate;
import com.tngtech.archunit.core.domain.AccessTarget;
import com.tngtech.archunit.core.domain.JavaClass;
import com.tngtech.archunit.core.domain.JavaConstructorCall;
import com.tngtech.archunit.core.domain.properties.HasName;
import com.tngtech.archunit.lang.ArchRule;
import java.util.List;
import java.util.Set;

/**
 * What TEST code may do, as rules over bytecode (the text rule in the check is the early gate, this
 * is the one a string concatenation cannot get around). Calls are matched on the resolved target,
 * so Class.forName("java.lang.Sys" + "tem") is a call to Class.forName whatever the string is. The
 * allowlist covers every type a test depends on; the call rules cover what an allowed type can
 * still do (System.exit, Files writes, reflection, method handles). Aborting a test with an
 * opentest4j exception or Assumptions is a runtime skip and is refused. The JVM itself cannot stop
 * System.exit in a test (the Security Manager is gone), so the verdict step compares the executed
 * set with the declared one.
 */
final class TestPurity {
  private TestPurity() {}

  private static final Set<String> JAVA_LANG_DENIED =
      Set.of(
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
          "ScopedValue");
  private static final Set<String> INVOKE_BOOTSTRAP =
      Set.of(
          "StringConcatFactory",
          "LambdaMetafactory",
          "MethodHandles",
          "MethodHandle",
          "MethodType",
          "CallSite");
  private static final Set<String> JAVA_IO_TYPES =
      Set.of(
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
          "PrintWriter",
          "InputStream",
          "OutputStream",
          "Reader",
          "Writer",
          "BufferedReader",
          "BufferedWriter",
          "InputStreamReader",
          "OutputStreamWriter");
  private static final Set<String> JAVA_UTIL_DENIED =
      Set.of(
          "ServiceLoader",
          "Scanner",
          "Formatter",
          "Formattable",
          "ResourceBundle",
          "PropertyResourceBundle",
          "ListResourceBundle");
  private static final Set<String> JUNIT_TYPES =
      Set.of(
          "Test",
          "Assertions",
          "DisplayName",
          "BeforeEach",
          "AfterEach",
          "BeforeAll",
          "AfterAll",
          "Nested");
  private static final Set<String> JAVA_NET_TYPES =
      Set.of(
          "URI",
          "URLEncoder",
          "URLDecoder",
          "InetSocketAddress",
          "InetAddress",
          "ConnectException",
          "SocketTimeoutException",
          "UnknownHostException");
  private static final Set<String> NIO_FILE_TYPES = Set.of("Path", "Files");
  private static final Set<String> HTTP_TYPES =
      Set.of(
          "HttpClient",
          "HttpHeaders",
          "HttpRequest",
          "HttpResponse",
          "HttpTimeoutException",
          "HttpConnectTimeoutException");
  private static final Set<String> PRIMITIVES =
      Set.of("void", "long", "int", "boolean", "byte", "short", "char", "float", "double");
  // Whole packages only where every type in them is pure value code or an in-memory library; every
  // package that can reach a file, a socket or a class loader is listed by TYPE above instead.
  private static final String[] PURE_PACKAGES = {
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
    "org.jspecify.annotations"
  };
  // The pinned rule classes: the only test classes that may use ArchUnit's own API. Named by
  // fully-qualified name (never by package), and each is a pinned file of the unit.
  private static final Set<String> RULE_CLASSES =
      Set.of(
          "service.architecture.ArchitectureTest",
          "service.architecture.CorePurity",
          "service.architecture.PurityNegativeTest",
          "service.architecture.TestPurity",
          "service.architecture.TestPurityTest");
  // The one test that reads a file (the observability registry), by fully-qualified name.
  private static final String REGISTRY_READER = "service.shell.ObservabilityContractTest";

  private static String outer(JavaClass c) {
    String name = c.getName();
    String pkg = c.getPackageName();
    String rest = name.substring(pkg.isEmpty() ? 0 : pkg.length() + 1);
    return rest.contains("$") ? rest.substring(0, rest.indexOf('$')) : rest;
  }

  private static String outerName(JavaClass c) {
    String name = c.getName();
    return name.contains("$") ? name.substring(0, name.indexOf('$')) : name;
  }

  /** True for a pinned rule class (by fully-qualified name, nested classes included). */
  static boolean isRuleClass(JavaClass c) {
    return RULE_CLASSES.contains(outerName(c));
  }

  static boolean isRegistryReader(JavaClass c) {
    return REGISTRY_READER.equals(outerName(c));
  }

  static boolean allowed(JavaClass c) {
    if (c.isArray()) {
      return allowed(c.getBaseComponentType());
    }
    if (PRIMITIVES.contains(c.getName())) {
      return true;
    }
    String pkg = c.getPackageName();
    String outer = outer(c);
    if (pkg.equals("service") || pkg.startsWith("service.")) {
      return true;
    }
    return switch (pkg) {
      case "java.lang" -> !JAVA_LANG_DENIED.contains(outer);
      case "java.lang.invoke" -> INVOKE_BOOTSTRAP.contains(outer);
      case "java.io" -> JAVA_IO_TYPES.contains(outer);
      case "java.nio" -> true;
      case "java.nio.file" -> NIO_FILE_TYPES.contains(outer);
      case "java.net" -> JAVA_NET_TYPES.contains(outer);
      case "java.net.http" -> HTTP_TYPES.contains(outer);
      case "java.util" -> !JAVA_UTIL_DENIED.contains(outer);
      case "java.util.concurrent.atomic", "java.util.concurrent.locks" -> true;
      case "org.junit.jupiter.api" -> JUNIT_TYPES.contains(outer);
      case "net.jqwik.api" ->
          Set.of(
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
                  "ArbitrarySupplier")
              .contains(outer);
      default -> pureEverywhere(pkg);
    };
  }

  private static boolean pureEverywhere(String pkg) {
    for (String allowed : PURE_PACKAGES) {
      if (pkg.equals(allowed) || pkg.startsWith(allowed + ".")) {
        return true;
      }
    }
    return false;
  }

  /**
   * What the unit's MAIN code may not do (a test could call a helper in it): write a file, spawn a
   * process, exit or halt the JVM. Runtime.halt is allowed only in the pinned Main (the drain
   * watchdog); evaluated by TestPurityTest on the real main classes and on planted fixtures.
   */
  // The only java.io / java.nio.file / java.nio.channels / java.net types the shipped main code
  // depends on (Logs wraps System.out, HttpApi writes the response body, Config binds a socket).
  private static final Set<String> MAIN_IO_ALLOWED =
      Set.of(
          "java.io.IOException",
          "java.io.UncheckedIOException",
          "java.io.OutputStream",
          "java.io.PrintStream",
          "java.net.InetSocketAddress",
          "java.net.URI");

  // Everything else main code may depend on, by package PREFIX (third party: only the packages
  // the shipped build's main code really uses). A package that is not here is refused: this is an
  // allowlist, so a JDK module added tomorrow (jdk.jshell, jdk.attach, java.management, ...) is
  // closed to main code without anyone having to name it.
  private static final String[] MAIN_PACKAGES = {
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
    "org.jspecify.annotations"
  };
  // Exactly these packages (no sub-package: com.sun.net.httpserver.spi is a service-loader seam).
  private static final Set<String> MAIN_EXACT_PACKAGES =
      Set.of("com.sun.net.httpserver", "io.opentelemetry.sdk");
  private static final Set<String> MAIN_UTIL_DENIED =
      Set.of(
          "ServiceLoader",
          "Scanner",
          "Formatter",
          "Formattable",
          "ResourceBundle",
          "PropertyResourceBundle",
          "ListResourceBundle",
          "Properties");

  private static boolean isMain(JavaClass c) {
    return outerName(c).equals("service.shell.Main");
  }

  /**
   * The closed world of main code. java.lang minus the denied types (Runtime only for the pinned
   * Main), java.util minus its file, spi and formatting types, the named I/O types, and the listed
   * packages; every other package (every jdk.*, com.sun.* other than the HTTP server, sun.*,
   * javax.*, java.lang.foreign / reflect / invoke / instrument / management, java.sql, java.rmi,
   * java.util.zip / logging / spi, ...) is refused by default.
   */
  static boolean mainAllowed(JavaClass c, boolean pinnedMain) {
    if (c.isArray()) {
      return mainAllowed(c.getBaseComponentType(), pinnedMain);
    }
    if (PRIMITIVES.contains(c.getName())) {
      return true;
    }
    String pkg = c.getPackageName();
    String outer = outer(c);
    if (pkg.equals("service") || pkg.startsWith("service.")) {
      return true;
    }
    if (MAIN_EXACT_PACKAGES.contains(pkg)) {
      return true;
    }
    return switch (pkg) {
      case "java.lang" ->
          !JAVA_LANG_DENIED.contains(outer) || (pinnedMain && outer.equals("Runtime"));
      case "java.io", "java.net" -> MAIN_IO_ALLOWED.contains(outerName(c));
      case "java.util" -> !MAIN_UTIL_DENIED.contains(outer);
      default -> inMainPackages(pkg);
    };
  }

  private static boolean inMainPackages(String pkg) {
    for (String allowed : MAIN_PACKAGES) {
      if (pkg.equals(allowed) || pkg.startsWith(allowed + ".")) {
        return true;
      }
    }
    return false;
  }

  static List<ArchRule> mainRules(String scope) {
    return List.of(
        classes()
            .that()
            .resideInAPackage(scope)
            .and(
                DescribedPredicate.not(
                    DescribedPredicate.describe("the pinned Main", TestPurity::isMain)))
            .should()
            .onlyDependOnClassesThat(
                DescribedPredicate.describe(
                    "on the main-code allowlist", (JavaClass c) -> mainAllowed(c, false)))
            .as("main code depends only on the main-code allowlist")
            .allowEmptyShould(true),
        classes()
            .that()
            .resideInAPackage(scope)
            .and(DescribedPredicate.describe("the pinned Main", TestPurity::isMain))
            .should()
            .onlyDependOnClassesThat(
                DescribedPredicate.describe(
                    "on the main-code allowlist (Runtime too)",
                    (JavaClass c) -> mainAllowed(c, true)))
            .as("the pinned Main depends only on the main-code allowlist")
            .allowEmptyShould(true),
        noClasses()
            .that()
            .resideInAPackage(scope)
            .should()
            .callConstructorWhere(targetOwner(simpleName("PrintStream")))
            .as("main code builds no PrintStream (it can name a file)"),
        noClasses()
            .that()
            .resideInAPackage(scope)
            .should()
            .dependOnClassesThat(
                resideInAnyPackage(
                        "java.lang.reflect..",
                        "java.lang.invoke..",
                        "java.lang.instrument..",
                        "sun..",
                        "jdk.internal..")
                    .or(simpleName("ClassLoader"))
                    .or(simpleName("Unsafe"))
                    .or(simpleName("Instrumentation")))
            .as("main code uses no reflection, class loader or instrumentation"),
        noClasses()
            .that()
            .resideInAPackage(scope)
            .should()
            .callMethodWhere(
                targetOwner(simpleName("System"))
                    .and(target(HasName.Predicates.nameMatching("set.*|load.*|clearProperty")))
                    .or(
                        targetOwner(simpleName("Class"))
                            .and(
                                target(
                                    HasName.Predicates.nameMatching(
                                        "forName|getMethod.*|getDeclared.*|getField.*"
                                            + "|getConstructor.*|newInstance|getClassLoader"
                                            + "|getResource.*|getProtectionDomain"))))
                    .or(
                        targetOwner(simpleName("Thread"))
                            .and(target(HasName.Predicates.nameMatching(".*ContextClassLoader")))))
            .as("main code rewires no system state and loads no class by name"),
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
                    .or(simpleName("Process"))
                    .or(simpleName("ProcessHandle")))
            .as("main code opens no file for writing and spawns no process"),
        noClasses()
            .that()
            .resideInAPackage(scope)
            .should()
            .callMethodWhere(
                targetOwner(simpleName("Files"))
                    .and(
                        DescribedPredicate.describe(
                            "a Files method that writes",
                            (com.tngtech.archunit.core.domain.JavaAccess<?> a) ->
                                a.getTarget()
                                    .getName()
                                    .matches(
                                        "write.*|newOutputStream|newBufferedWriter|copy|move"
                                            + "|delete.*|create.*|set.*")))
                    .or(
                        targetOwner(simpleName("System"))
                            .and(target(HasName.Predicates.nameMatching("exit"))))
                    .or(
                        targetOwner(simpleName("Runtime"))
                            .and(target(HasName.Predicates.nameMatching("exec|exit")))))
            .as("main code writes no file and never exits the JVM"),
        noClasses()
            .that()
            .resideInAPackage(scope)
            .and(
                DescribedPredicate.not(
                    DescribedPredicate.describe(
                        "the pinned Main",
                        (JavaClass c) -> outerName(c).equals("service.shell.Main"))))
            .should()
            .callMethodWhere(
                targetOwner(simpleName("Runtime"))
                    .and(
                        target(
                            HasName.Predicates.nameMatching(
                                "halt|addShutdownHook|removeShutdownHook"))))
            .as("main code halts the JVM and registers shutdown hooks only in the pinned Main"));
  }

  static List<ArchRule> rules(String scope) {
    DescribedPredicate<JavaClass> allowedDependency =
        DescribedPredicate.describe("on the allowlist for test code", TestPurity::allowed);
    return List.of(
        noClasses()
            .that()
            .resideInAPackage(scope)
            .should()
            .callMethodWhere(
                targetOwner(simpleName("System"))
                    .and(
                        target(
                            HasName.Predicates.nameMatching(
                                "exit|setSecurityManager|load|loadLibrary|setProperty|clearProperty|getProperty|getenv|getProperties|console"
                                    + "|setProperties|setOut|setErr|setIn")))
                    .or(targetOwner(simpleName("Runtime"))))
            .as("tests never exit or halt the JVM"),
        noClasses()
            .that()
            .resideInAPackage(scope)
            .should()
            .callMethodWhere(
                targetOwner(resideInAnyPackage("java.lang.reflect..", "java.lang.invoke.."))
                    .or(targetOwner(simpleName("ClassLoader")))
                    .or(
                        targetOwner(simpleName("Class"))
                            .and(
                                target(
                                    HasName.Predicates.nameMatching(
                                        "forName|newInstance|getMethod.*|getDeclared.*|getField.*"
                                            + "|getConstructor.*|getClassLoader|getResource.*|getModule")))))
            .as("tests use no reflection or method handles"),
        noClasses()
            .that()
            .resideInAPackage(scope)
            .should()
            .dependOnClassesThat(
                resideInAnyPackage("org.opentest4j..")
                    .or(simpleName("Assumptions"))
                    .or(simpleName("Assume")))
            .as("tests raise no abort or skip"),
        noClasses()
            .that()
            .resideInAPackage(scope)
            .should()
            .callMethodWhere(
                targetOwner(simpleName("Files"))
                    .and(
                        DescribedPredicate.describe(
                            "a Files method that writes",
                            (com.tngtech.archunit.core.domain.JavaAccess<?> a) ->
                                !a.getTarget()
                                    .getName()
                                    .matches(
                                        "readString|readAllLines|readAllBytes|exists|isRegularFile"
                                            + "|isDirectory|lines|list|size|newBufferedReader"
                                            + "|isReadable|notExists"))))
            .as("tests write no files"),
        noClasses()
            .that()
            .resideInAPackage(scope)
            .should()
            .dependOnClassesThat(
                simpleName("Process")
                    .or(simpleName("ProcessBuilder"))
                    .or(simpleName("ProcessHandle")))
            .as("tests start no process"),
        noClasses()
            .that()
            .resideInAPackage(scope)
            .should()
            .accessTargetWhere(
                DescribedPredicate.describe(
                    "a call of, or reference to, a method named main",
                    (com.tngtech.archunit.core.domain.JavaAccess<?> a) ->
                        a.getTarget().getName().equals("main")))
            .as(
                "tests call no main method, by call or by reference: it can install a shutdown path"),
        noClasses()
            .that()
            .resideInAPackage(scope)
            .and(
                DescribedPredicate.not(
                    DescribedPredicate.describe(
                        "the registry reader", TestPurity::isRegistryReader)))
            .should()
            .callMethodWhere(targetOwner(simpleName("Files")))
            .as("tests read no file but the observability registry"),
        noClasses()
            .that()
            .resideInAPackage(scope)
            .should()
            .accessFieldWhere(
                targetOwner(simpleName("System"))
                    .and(target(HasName.Predicates.nameMatching("out|err|in"))))
            .as("tests touch no process-wide state: no standard streams"),
        noClasses()
            .that()
            .resideInAPackage(scope)
            .should()
            .callMethodWhere(
                targetOwner(simpleName("Thread"))
                    .and(
                        target(
                            HasName.Predicates.nameMatching(
                                "setDefaultUncaughtExceptionHandler|getAllStackTraces|getStackTrace"
                                    + "|setContextClassLoader|getContextClassLoader"))))
            .as("tests touch no process-wide state: no thread hooks"),
        noClasses()
            .that()
            .resideInAPackage(scope)
            .should()
            .callMethodWhere(
                targetOwner(simpleName("BodyHandlers").or(simpleName("BodyPublishers")))
                    .and(target(HasName.Predicates.nameMatching("ofFile.*")))
                    .or(
                        targetOwner(simpleName("Path"))
                            .and(target(HasName.Predicates.nameMatching("toFile|toUri")))))
            .as("tests write no files: no file body handler, no Path.toFile"),
        noClasses()
            .that()
            .resideInAPackage(scope)
            .should()
            .callConstructorWhere(
                DescribedPredicate.describe(
                    "a stream or writer built on a file name",
                    (JavaConstructorCall c) ->
                        Set.of("PrintStream", "PrintWriter", "Formatter", "Scanner")
                                .contains(c.getTargetOwner().getSimpleName())
                            && !c.getTarget().getRawParameterTypes().isEmpty()
                            && Set.of("java.lang.String", "java.io.File", "java.nio.file.Path")
                                .contains(c.getTarget().getRawParameterTypes().get(0).getName())))
            .as("tests write no files: no writer on a path"),
        noClasses()
            .that()
            .resideInAPackage(scope)
            .should()
            .accessTargetWhere(
                DescribedPredicate.describe(
                    "a method reference to exit, halt, a reflection call or Runtime",
                    (com.tngtech.archunit.core.domain.JavaAccess<?> a) ->
                        a.getTarget() instanceof AccessTarget.MethodReferenceTarget
                            && (a.getTarget().getOwner().getSimpleName().equals("Runtime")
                                || (a.getTarget().getOwner().getSimpleName().equals("System")
                                    && a.getTarget()
                                        .getName()
                                        .matches(
                                            "exit|load|loadLibrary|getenv|getProperty|setProperty"))
                                || a.getTarget()
                                    .getOwner()
                                    .getName()
                                    .startsWith("java.lang.reflect")
                                || a.getTarget().getOwner().getSimpleName().equals("ClassLoader")
                                || (a.getTarget().getOwner().getSimpleName().equals("Class")
                                    && a.getTarget()
                                        .getName()
                                        .matches(
                                            "forName|newInstance|getMethod.*|getDeclared.*|getField.*|getConstructor.*|getClassLoader|getResource.*")))))
            .as("tests never exit or halt the JVM, not even by method reference"),
        classes()
            .that()
            .resideInAPackage(scope)
            .and(
                DescribedPredicate.not(
                    DescribedPredicate.describe("a pinned rule class", TestPurity::isRuleClass)))
            .should()
            .onlyDependOnClassesThat(allowedDependency)
            .as("tests depend only on the allowlist"));
  }
}
