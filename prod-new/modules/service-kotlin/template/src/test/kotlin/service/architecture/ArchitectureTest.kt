package service.architecture

import com.tngtech.archunit.base.DescribedPredicate
import com.tngtech.archunit.core.domain.JavaClass
import com.tngtech.archunit.core.importer.ImportOption
import com.tngtech.archunit.junit.AnalyzeClasses
import com.tngtech.archunit.junit.ArchTest
import com.tngtech.archunit.lang.ArchRule
import com.tngtech.archunit.lang.syntax.ArchRuleDefinition.classes
import com.tngtech.archunit.lang.syntax.ArchRuleDefinition.noClasses

/** The zone boundaries as executable rules: core is pure, orchestration never reaches the shell. */
@AnalyzeClasses(packages = ["service"], importOptions = [ImportOption.DoNotIncludeTests::class])
class ArchitectureTest {
    companion object {
        // Config and the classes the compiler nests in it (its companion): the one place the environment is read.
        private val configOrItsCompanion =
            DescribedPredicate.describe<JavaClass>("Config or its companion") {
                it.name == "service.shell.Config" || it.name.startsWith("service.shell.Config$")
            }

        @JvmField
        @ArchTest
        val coreImportsNothingFromTheShellOrOrchestration: ArchRule =
            noClasses()
                .that()
                .resideInAPackage("service.core..")
                .should()
                .dependOnClassesThat()
                .resideInAnyPackage("service.shell..", "service.orchestration..")

        @JvmField
        @ArchTest
        val coreUsesOnlyTheJdkValueTypesAndKotlinBasics: ArchRule =
            classes()
                .that()
                .resideInAPackage("service.core..")
                .should()
                .onlyDependOnClassesThat()
                .resideInAnyPackage(
                    "service.core..",
                    "java.lang..",
                    "java.util..",
                    "kotlin..",
                    "org.jetbrains.annotations..",
                )

        @JvmField
        @ArchTest
        val orchestrationNeverDependsOnTheShell: ArchRule =
            noClasses()
                .that()
                .resideInAPackage("service.orchestration..")
                .should()
                .dependOnClassesThat()
                .resideInAPackage("service.shell..")

        @JvmField
        @ArchTest
        val orchestrationUsesNoVendorClients: ArchRule =
            noClasses()
                .that()
                .resideInAPackage("service.orchestration..")
                .should()
                .dependOnClassesThat()
                .resideInAnyPackage(
                    "io.opentelemetry..",
                    "io.micrometer..",
                    "com.sun.net..",
                    "java.net..",
                    "java.io..",
                )

        @JvmField
        @ArchTest
        val onlyConfigReadsTheEnvironment: ArchRule =
            noClasses()
                .that(DescribedPredicate.not(configOrItsCompanion))
                .should()
                .callMethod(System::class.java, "getenv")
                .orShould()
                .callMethod(System::class.java, "getenv", String::class.java)
                .orShould()
                .callMethod(System::class.java, "getProperty", String::class.java)

        @JvmField
        @ArchTest
        val corePurityAllowlist: ArchRule = CorePurity.all("service.core")
    }
}
