package service.architecture;

import static com.tngtech.archunit.core.domain.JavaAccess.Predicates.target;
import static com.tngtech.archunit.core.domain.JavaAccess.Predicates.targetOwner;
import static com.tngtech.archunit.core.domain.JavaClass.Predicates.resideInAnyPackage;
import static com.tngtech.archunit.core.domain.JavaClass.Predicates.simpleName;
import static com.tngtech.archunit.lang.syntax.ArchRuleDefinition.classes;
import static com.tngtech.archunit.lang.syntax.ArchRuleDefinition.noClasses;

import com.tngtech.archunit.base.DescribedPredicate;
import com.tngtech.archunit.core.domain.JavaClass;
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
  private static final Set<String> JAVA_IO_DENIED =
      Set.of(
          "FileOutputStream",
          "FileWriter",
          "RandomAccessFile",
          "FileDescriptor",
          "File",
          "FileInputStream",
          "FileReader",
          "Console");
  private static final Set<String> JUNIT_DENIED = Set.of("Assumptions");
  private static final Set<String> PRIMITIVES =
      Set.of("void", "long", "int", "boolean", "byte", "short", "char", "float", "double");
  private static final String[] ALLOWED_PACKAGES = {
    "java.util",
    "java.time",
    "java.math",
    "java.text",
    "java.net",
    "java.nio.file",
    "java.nio.charset",
    "java.security",
    "java.lang.annotation",
    "java.lang.runtime",
    "javax.net.ssl",
    "com.sun.net.httpserver",
    "org.junit.jupiter.api",
    "org.junit.jupiter.params",
    "net.jqwik.api",
    "io.opentelemetry",
    "io.micrometer",
    "io.prometheus",
    "org.jspecify.annotations"
  };

  private static String outer(JavaClass c) {
    String name = c.getName();
    String pkg = c.getPackageName();
    String rest = name.substring(pkg.isEmpty() ? 0 : pkg.length() + 1);
    return rest.contains("$") ? rest.substring(0, rest.indexOf('$')) : rest;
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
      case "java.io" -> !JAVA_IO_DENIED.contains(outer);
      case "java.nio" -> true;
      default -> allowedElsewhere(pkg, outer);
    };
  }

  private static boolean allowedElsewhere(String pkg, String outer) {
    if (pkg.equals("java.util") && outer.equals("ServiceLoader")) {
      return false;
    }
    if (pkg.equals("org.junit.jupiter.api") && JUNIT_DENIED.contains(outer)) {
      return false;
    }
    if (pkg.startsWith("org.junit.jupiter.api.condition")) {
      return false;
    }
    for (String allowed : ALLOWED_PACKAGES) {
      if (pkg.equals(allowed) || pkg.startsWith(allowed + ".")) {
        return true;
      }
    }
    return false;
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
            .and()
            .doNotHaveSimpleName("ObservabilityContractTest")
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
        classes()
            .that()
            .resideInAPackage(scope)
            .and()
            .resideOutsideOfPackage("service.architecture..")
            .should()
            .onlyDependOnClassesThat(allowedDependency)
            .as("tests depend only on the allowlist"));
  }
}
