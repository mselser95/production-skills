package service.architecture;

import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.tngtech.archunit.core.domain.JavaClasses;
import com.tngtech.archunit.core.importer.ClassFileImporter;
import com.tngtech.archunit.core.importer.ImportOption;
import com.tngtech.archunit.lang.ArchRule;
import java.util.List;
import org.junit.jupiter.api.Test;

/**
 * The purity rules must be able to fail: each planted family is caught by the rule that names it.
 */
class PurityNegativeTest {
  private static final List<String[]> FAMILIES =
      List.of(
          new String[] {"clock", "no clock"},
          new String[] {"random", "allowlist"},
          new String[] {"system", "allowlist"},
          new String[] {"process", "allowlist"},
          new String[] {"thread", "allowlist"},
          new String[] {"concurrent", "allowlist"},
          new String[] {"reflect", "no reflection"},
          new String[] {"invoke", "allowlist"},
          new String[] {"serviceloader", "allowlist"},
          new String[] {"io", "allowlist"},
          new String[] {"nio", "allowlist"},
          new String[] {"staticmutable", "no static mutable"},
          new String[] {"entropy", "no entropy"},
          new String[] {"recordarray", "no array state"},
          new String[] {"collectionstate", "no collection state"});

  @Test
  void everyViolationFamilyIsCaught() {
    JavaClasses fixtures = new ClassFileImporter().importPackages("service.archfixtures");
    for (String[] family : FAMILIES) {
      String zone = "service.archfixtures." + family[0];
      boolean caught = false;
      for (ArchRule rule : CorePurity.rules(zone)) {
        if (rule.getDescription().contains(family[1]) && rule.evaluate(fixtures).hasViolation()) {
          caught = true;
        }
      }
      assertTrue(caught, "family " + family[0] + " must violate a rule named '" + family[1] + "'");
    }
  }

  @Test
  void theRealCoreViolatesNothing() {
    JavaClasses core =
        new ClassFileImporter()
            .withImportOption(ImportOption.Predefined.DO_NOT_INCLUDE_TESTS)
            .importPackages("service.core");
    for (ArchRule rule : CorePurity.rules("service.core")) {
      assertFalse(rule.evaluate(core).hasViolation(), rule.getDescription());
    }
  }
}
