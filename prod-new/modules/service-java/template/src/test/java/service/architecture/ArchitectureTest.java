package service.architecture;

import static com.tngtech.archunit.lang.syntax.ArchRuleDefinition.classes;
import static com.tngtech.archunit.lang.syntax.ArchRuleDefinition.noClasses;

import com.tngtech.archunit.core.domain.JavaClasses;
import com.tngtech.archunit.core.importer.ImportOption;
import com.tngtech.archunit.junit.AnalyzeClasses;
import com.tngtech.archunit.junit.ArchTest;
import com.tngtech.archunit.lang.ArchRule;
import service.shell.Config;

/** The zone boundaries as executable rules: core is pure, orchestration never reaches the shell. */
@AnalyzeClasses(packages = "service", importOptions = ImportOption.DoNotIncludeTests.class)
class ArchitectureTest {
  @ArchTest
  static final ArchRule coreImportsNothingFromTheShellOrOrchestration =
      noClasses()
          .that()
          .resideInAPackage("service.core..")
          .should()
          .dependOnClassesThat()
          .resideInAnyPackage("service.shell..", "service.orchestration..");

  @ArchTest
  static final ArchRule coreUsesOnlyTheJdkValueTypesAndNullness =
      classes()
          .that()
          .resideInAPackage("service.core..")
          .should()
          .onlyDependOnClassesThat()
          .resideInAnyPackage("service.core..", "java.lang..", "java.util..", "org.jspecify..");

  @ArchTest
  static final ArchRule orchestrationNeverDependsOnTheShell =
      noClasses()
          .that()
          .resideInAPackage("service.orchestration..")
          .should()
          .dependOnClassesThat()
          .resideInAPackage("service.shell..");

  @ArchTest
  static final ArchRule orchestrationUsesNoVendorClients =
      noClasses()
          .that()
          .resideInAPackage("service.orchestration..")
          .should()
          .dependOnClassesThat()
          .resideInAnyPackage(
              "io.opentelemetry..", "io.micrometer..", "com.sun.net..", "java.net..", "java.io..");

  @ArchTest
  static final ArchRule onlyConfigReadsTheEnvironment =
      noClasses()
          .that()
          .areNotAssignableTo(Config.class)
          .should()
          .callMethod(System.class, "getenv")
          .orShould()
          .callMethod(System.class, "getenv", String.class)
          .orShould()
          .callMethod(System.class, "getProperty", String.class);

  @ArchTest
  static void corePurityAllowlist(JavaClasses classes) {
    for (ArchRule rule : CorePurity.rules("service.core")) {
      rule.check(classes);
    }
  }
}
