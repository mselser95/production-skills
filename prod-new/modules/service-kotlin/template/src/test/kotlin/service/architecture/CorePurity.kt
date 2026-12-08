package service.architecture

import com.tngtech.archunit.base.DescribedPredicate
import com.tngtech.archunit.core.domain.JavaAccess.Predicates.target
import com.tngtech.archunit.core.domain.JavaAccess.Predicates.targetOwner
import com.tngtech.archunit.core.domain.JavaClass
import com.tngtech.archunit.core.domain.JavaClass.Predicates.assignableTo
import com.tngtech.archunit.core.domain.JavaClass.Predicates.resideInAPackage
import com.tngtech.archunit.core.domain.properties.HasName
import com.tngtech.archunit.lang.ArchRule
import com.tngtech.archunit.lang.CompositeArchRule
import com.tngtech.archunit.lang.syntax.ArchRuleDefinition.classes
import com.tngtech.archunit.lang.syntax.ArchRuleDefinition.noClasses
import com.tngtech.archunit.lang.syntax.ArchRuleDefinition.noFields

/**
 * The purity of a zone as an ALLOWLIST over bytecode, where every call is a resolved owner and method (source text
 * hides `println`, `TODO()`, `exitProcess`, aliases and star imports; the class file does not). What the zone may
 * depend on is listed, everything else (System, Runtime, Thread, ProcessBuilder, reflection, invocation,
 * ServiceLoader, executors, Random, UUID, IO, clocks, kotlin.io, kotlin.concurrent, kotlin.system,
 * kotlin.coroutines) is outside the list by construction. Calls that stay inside an allowed type (Instant.now,
 * Class.forName) and mutable static state (a Kotlin `object` or top-level `var`) are separate rules. The same rules
 * run on the real core (must pass) and on planted fixtures (must each fail), see PurityNegativeTest.
 */
object CorePurity {
    private val PRIMITIVES = setOf("void", "long", "int", "boolean", "byte", "short", "char")

    private val JAVA_LANG =
        setOf(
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
            "FunctionalInterface",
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
            "ClassCastException",
        )

    private val JAVA_UTIL =
        setOf(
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
            "Queue",
        )

    private val JAVA_TIME =
        setOf(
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
            "MonthDay",
        )

    // The Kotlin runtime a pure zone may touch: null checks, the metadata annotation, the enum entries list, and the
    // collection helpers. Every other kotlin.* owner (io, concurrent, system, random, time, reflect, coroutines,
    // jvm.JvmStatic ...) is outside the list.
    private val KOTLIN =
        setOf(
            "kotlin.Metadata",
            "kotlin.jvm.internal.Intrinsics",
            "kotlin.jvm.internal.DefaultConstructorMarker",
            "kotlin.enums.EnumEntries",
            "kotlin.enums.EnumEntriesKt",
            "kotlin.collections.SetsKt",
            "kotlin.collections.CollectionsKt",
            "kotlin.collections.MapsKt",
        )

    // The nullability annotations the Kotlin compiler writes on every field and parameter.
    private val NULLABILITY = setOf("NotNull", "Nullable")

    private val MUTABLE_STATIC_TYPES =
        setOf(
            "java.util.HashSet",
            "java.util.ArrayList",
            "java.util.HashMap",
            "java.util.TreeMap",
            "java.util.TreeSet",
            "java.util.LinkedHashMap",
            "java.util.LinkedHashSet",
            "java.util.ArrayDeque",
            "java.lang.StringBuilder",
        )

    fun allowed(
        c: JavaClass,
        zone: String,
    ): Boolean {
        if (c.isArray) {
            return allowed(c.baseComponentType, zone)
        }
        val name = c.name
        if (name in PRIMITIVES) {
            return true
        }
        val pkg = c.packageName
        val rest = name.substring(if (pkg.isEmpty()) 0 else pkg.length + 1)
        val outer = rest.substringBefore('$')
        if (pkg == zone || pkg.startsWith("$zone.")) {
            return true
        }
        if (pkg.startsWith("kotlin")) {
            return (pkg + "." + outer) in KOTLIN
        }
        if (pkg == "org.jetbrains.annotations") {
            return outer in NULLABILITY
        }
        return when (pkg) {
            "java.lang" -> outer in JAVA_LANG
            "java.util" -> outer in JAVA_UTIL
            "java.time" -> outer in JAVA_TIME
            "java.math" -> true
            else -> false
        }
    }

    fun rules(zone: String): List<ArchRule> = base(zone) + more(zone)

    /** Every rule of [rules] as one ArchRule: the one test a contributor sees, red when any family is crossed. */
    fun all(zone: String): ArchRule {
        val rules = rules(zone)
        var composite = CompositeArchRule.of(rules.first())
        for (rule in rules.drop(1)) {
            composite = composite.and(rule)
        }
        return composite
    }

    private val collections =
        assignableTo(Collection::class.java).or(assignableTo(Map::class.java))

    private fun more(zone: String): List<ArchRule> =
        listOf(
            noFields()
                .that()
                .areDeclaredInClassesThat()
                .resideInAPackage("$zone..")
                .and()
                .doNotHaveName("\$ENTRIES")
                .should()
                .haveRawType(collections)
                .`as`("no collection state: a Set, List or Map held by a value is copied per event, in $zone")
                .allowEmptyShould(true),
            noClasses()
                .that()
                .resideInAPackage("$zone..")
                .should()
                .callMethod(Any::class.java, "hashCode")
                .`as`("no entropy: Object.hashCode in $zone"),
            noFields()
                .that()
                .areDeclaredInClassesThat(DescribedPredicate.describe("enums") { it.isEnum })
                .and()
                .areDeclaredInClassesThat()
                .resideInAPackage("$zone..")
                .and()
                .areNotStatic()
                .should()
                .notBeFinal()
                .`as`("no enum state: an enum constant is a singleton, its fields are final in $zone")
                .allowEmptyShould(true),
            noFields()
                .that()
                .areDeclaredInClassesThat()
                .resideInAPackage("$zone..")
                .and()
                .doNotHaveName("\$VALUES")
                .should()
                .haveRawType(DescribedPredicate.describe("an array") { it.isArray })
                .`as`("no array state: a data class or class holding an array is mutable in $zone"),
        )

    private fun base(zone: String): List<ArchRule> {
        val allowedDependency =
            DescribedPredicate.describe<JavaClass>("on the purity allowlist of $zone") {
                allowed(it, zone)
            }
        return listOf(
            classes()
                .that()
                .resideInAPackage("$zone..")
                .should()
                .onlyDependOnClassesThat(allowedDependency)
                .`as`("allowlist: $zone depends only on listed types"),
            noClasses()
                .that()
                .resideInAPackage("$zone..")
                .should()
                .callMethodWhere(
                    targetOwner(resideInAPackage("java.time.."))
                        .and(target(HasName.Predicates.nameMatching("now|systemDefault"))),
                ).`as`("no clock: $zone never reads the time"),
            noClasses()
                .that()
                .resideInAPackage("$zone..")
                .should()
                .callMethodWhere(
                    targetOwner(assignableTo(Class::class.java)).and(
                        target(
                            HasName.Predicates.nameMatching(
                                "forName|newInstance|getMethod.*|getDeclared.*|getField.*|" +
                                    "getConstructor.*|getClassLoader|getResource.*",
                            ),
                        ),
                    ),
                ).`as`("no reflection by name: $zone"),
            noFields()
                .that()
                .areDeclaredInClassesThat()
                .resideInAPackage("$zone..")
                .and()
                .areStatic()
                .and()
                .doNotHaveName("\$VALUES")
                .should()
                .notBeFinal()
                .`as`("no static mutable state (non-final static): $zone"),
            noFields()
                .that()
                .areDeclaredInClassesThat()
                .resideInAPackage("$zone..")
                .and()
                .areStatic()
                .and()
                .doNotHaveName("\$VALUES")
                .should()
                .haveRawType(
                    DescribedPredicate.describe<JavaClass>("a mutable collection or an array") {
                        it.isArray || it.name in MUTABLE_STATIC_TYPES
                    },
                ).`as`("no static mutable state (mutable static type): $zone"),
        )
    }
}
