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
 * The allowlist for test code is run on the real test classes (must pass) and on planted ones (must
 * each fail).
 */
class TestPurityTest {
  private static final List<String[]> FAMILIES =
      List.of(
          new String[] {"exit", "tests never exit"},
          new String[] {"halt", "tests never exit"},
          new String[] {"forname", "tests use no reflection"},
          new String[] {"reflect", "tests use no reflection"},
          new String[] {"invoke", "tests use no reflection"},
          new String[] {"abort", "tests raise no abort"},
          new String[] {"assume", "tests raise no abort"},
          new String[] {"filewrite", "tests write no files"},
          new String[] {"process", "tests start no process"},
          new String[] {"channel", "tests depend only on the allowlist"},
          new String[] {"fileread", "tests read no file but the observability registry"},
          new String[] {"sysprop", "tests never exit"},
          new String[] {"getenv", "tests never exit"},
          new String[] {"stdout", "no standard streams"},
          new String[] {"threadhook", "no thread hooks"},
          new String[] {"management", "tests depend only on the allowlist"},
          new String[] {"ioclass", "tests depend only on the allowlist"},
          new String[] {"getresource", "tests use no reflection"},
          new String[] {"processhandle", "tests start no process"});

  @Test
  void theRealTestsStayInsideTheAllowlist() {
    JavaClasses tests =
        new ClassFileImporter()
            .withImportOption(new ImportOption.OnlyIncludeTests())
            .withImportOption(location -> !location.contains("/archfixtures/"))
            .importPackages("service");
    assertTrue(tests.size() > 5, "the test classes were not imported");
    for (ArchRule rule : TestPurity.rules("service..")) {
      assertFalse(rule.evaluate(tests).hasViolation(), rule.getDescription());
    }
  }

  @Test
  void everyPlantedTestViolationIsCaught() {
    JavaClasses fixtures = new ClassFileImporter().importPackages("service.archfixtures.tests");
    for (String[] family : FAMILIES) {
      boolean caught = false;
      for (ArchRule rule : TestPurity.rules("service.archfixtures.tests." + family[0])) {
        if (rule.getDescription().contains(family[1]) && rule.evaluate(fixtures).hasViolation()) {
          caught = true;
        }
      }
      assertTrue(caught, "family " + family[0] + " must violate '" + family[1] + "'");
    }
  }
}
