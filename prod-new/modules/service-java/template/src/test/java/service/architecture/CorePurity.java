package service.architecture;

import static com.tngtech.archunit.core.domain.JavaAccess.Predicates.target;
import static com.tngtech.archunit.core.domain.JavaAccess.Predicates.targetOwner;
import static com.tngtech.archunit.core.domain.JavaClass.Predicates.assignableTo;
import static com.tngtech.archunit.core.domain.JavaClass.Predicates.resideInAPackage;
import static com.tngtech.archunit.lang.syntax.ArchRuleDefinition.classes;
import static com.tngtech.archunit.lang.syntax.ArchRuleDefinition.noClasses;
import static com.tngtech.archunit.lang.syntax.ArchRuleDefinition.noFields;

import com.tngtech.archunit.base.DescribedPredicate;
import com.tngtech.archunit.core.domain.JavaClass;
import com.tngtech.archunit.core.domain.properties.HasName;
import com.tngtech.archunit.lang.ArchRule;
import java.util.ArrayList;
import java.util.List;
import java.util.Set;

/**
 * The purity of a zone as an ALLOWLIST over bytecode: what the zone may depend on is listed,
 * everything else (System, Runtime, Thread, ProcessBuilder, reflection, invocation, ServiceLoader,
 * executors, Random, UUID, IO, clocks) is outside the list by construction. Calls that stay inside
 * an allowed type (Instant.now, Class.forName) and mutable static state are separate rules. The
 * same rules are run on the real core (must pass) and on planted fixtures (must each fail), see
 * PurityNegativeTest.
 */
final class CorePurity {
  private CorePurity() {}

  private static final Set<String> PRIMITIVES =
      Set.of("void", "long", "int", "boolean", "byte", "short", "char");
  private static final Set<String> JAVA_LANG =
      Set.of(
          "Object",
          "String",
          "Long",
          "Integer",
          "Boolean",
          "Enum",
          "Record",
          "Math",
          "Comparable",
          "CharSequence",
          "Iterable",
          "Class",
          "Override",
          "Deprecated",
          "SuppressWarnings",
          "FunctionalInterface",
          "SafeVarargs",
          "IllegalArgumentException",
          "IllegalStateException",
          "NullPointerException",
          "ArithmeticException",
          "RuntimeException",
          "Exception",
          "Throwable",
          "StringBuilder",
          "Number",
          "Void",
          "Character",
          "Byte",
          "Short",
          "UnsupportedOperationException",
          "IndexOutOfBoundsException",
          "ClassCastException");
  private static final Set<String> JAVA_UTIL =
      Set.of(
          "Set",
          "Map",
          "List",
          "Collection",
          "Iterator",
          "Optional",
          "Objects",
          "HashSet",
          "HashMap",
          "ArrayList",
          "TreeMap",
          "TreeSet",
          "LinkedHashMap",
          "LinkedHashSet",
          "Collections",
          "Arrays",
          "Comparator",
          "SequencedCollection",
          "SequencedSet",
          "SequencedMap",
          "NavigableMap",
          "NavigableSet",
          "SortedMap",
          "SortedSet",
          "Deque",
          "ArrayDeque",
          "Queue");
  private static final Set<String> JAVA_TIME =
      Set.of(
          "Duration",
          "Instant",
          "LocalDate",
          "LocalDateTime",
          "LocalTime",
          "Period",
          "ZoneOffset",
          "DayOfWeek",
          "Month",
          "Year",
          "YearMonth",
          "MonthDay");
  private static final Set<String> MUTABLE_STATIC_TYPES =
      Set.of(
          "java.util.HashSet",
          "java.util.ArrayList",
          "java.util.HashMap",
          "java.util.TreeMap",
          "java.util.TreeSet",
          "java.util.LinkedHashMap",
          "java.util.LinkedHashSet",
          "java.util.ArrayDeque",
          "java.lang.StringBuilder");

  static boolean allowed(JavaClass c, String zone) {
    if (c.isArray()) {
      return allowed(c.getBaseComponentType(), zone);
    }
    String name = c.getName();
    if (PRIMITIVES.contains(name)) {
      return true;
    }
    String pkg = c.getPackageName();
    String rest = name.substring(pkg.isEmpty() ? 0 : pkg.length() + 1);
    String outer = rest.contains("$") ? rest.substring(0, rest.indexOf('$')) : rest;
    if (pkg.equals(zone) || pkg.startsWith(zone + ".") || pkg.equals("org.jspecify.annotations")) {
      return true;
    }
    return switch (pkg) {
      case "java.lang" -> JAVA_LANG.contains(outer);
      case "java.util" -> JAVA_UTIL.contains(outer);
      case "java.time" -> JAVA_TIME.contains(outer);
      case "java.math" -> true;
      default -> false;
    };
  }

  static List<ArchRule> rules(String zone) {
    List<ArchRule> all = new ArrayList<>(base(zone));
    all.addAll(more(zone));
    return all;
  }

  private static List<ArchRule> more(String zone) {
    return List.of(
        noClasses()
            .that()
            .resideInAPackage(zone + "..")
            .should()
            .callMethod(Object.class, "hashCode")
            .as("no entropy: Object.hashCode in " + zone),
        noFields()
            .that()
            .areDeclaredInClassesThat(DescribedPredicate.describe("enums", JavaClass::isEnum))
            .and()
            .areDeclaredInClassesThat()
            .resideInAPackage(zone + "..")
            .and()
            .areNotStatic()
            .should()
            .notBeFinal()
            .as("no enum state: an enum constant is a singleton, its fields are final in " + zone)
            .allowEmptyShould(true),
        noFields()
            .that()
            .areDeclaredInClassesThat()
            .resideInAPackage(zone + "..")
            .and()
            .doNotHaveName("$VALUES")
            .should()
            .haveRawType(DescribedPredicate.describe("an array", JavaClass::isArray))
            .as("no array state: a record or class holding an array is mutable in " + zone),
        noFields()
            .that()
            .areDeclaredInClassesThat()
            .resideInAPackage(zone + "..")
            .should()
            .haveRawType(
                DescribedPredicate.describe(
                    "a java.util.Collection or java.util.Map",
                    (JavaClass c) ->
                        c.isAssignableTo(java.util.Collection.class)
                            || c.isAssignableTo(java.util.Map.class)))
            .as(
                "no collection state: a value that holds a collection grows with its history in "
                    + zone)
            .allowEmptyShould(true));
  }

  private static List<ArchRule> base(String zone) {
    DescribedPredicate<JavaClass> allowedDependency =
        DescribedPredicate.describe("on the purity allowlist of " + zone, c -> allowed(c, zone));
    return List.of(
        classes()
            .that()
            .resideInAPackage(zone + "..")
            .should()
            .onlyDependOnClassesThat(allowedDependency)
            .as("allowlist: " + zone + " depends only on listed types"),
        noClasses()
            .that()
            .resideInAPackage(zone + "..")
            .should()
            .callMethodWhere(
                targetOwner(resideInAPackage("java.time.."))
                    .and(target(HasName.Predicates.nameMatching("now|systemDefault"))))
            .as("no clock: " + zone + " never reads the time"),
        noClasses()
            .that()
            .resideInAPackage(zone + "..")
            .should()
            .callMethodWhere(
                targetOwner(assignableTo(Class.class))
                    .and(
                        target(
                            HasName.Predicates.nameMatching(
                                "forName|newInstance|getMethod.*|getDeclared.*|getField.*|"
                                    + "getConstructor.*|getClassLoader|getResource.*"))))
            .as("no reflection by name: " + zone),
        noFields()
            .that()
            .areDeclaredInClassesThat()
            .resideInAPackage(zone + "..")
            .and()
            .areStatic()
            .and()
            .doNotHaveName("$VALUES")
            .should()
            .notBeFinal()
            .as("no static mutable state (non-final static): " + zone),
        noFields()
            .that()
            .areDeclaredInClassesThat()
            .resideInAPackage(zone + "..")
            .and()
            .areStatic()
            .and()
            .doNotHaveName("$VALUES")
            .should()
            .haveRawType(
                DescribedPredicate.describe(
                    "a mutable collection or an array",
                    (JavaClass c) -> c.isArray() || MUTABLE_STATIC_TYPES.contains(c.getName())))
            .as("no static mutable state (mutable static type): " + zone));
  }
}
