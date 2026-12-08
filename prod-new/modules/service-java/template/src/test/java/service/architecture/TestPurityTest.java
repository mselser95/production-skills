package service.architecture;

import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.tngtech.archunit.core.domain.JavaClasses;
import com.tngtech.archunit.core.importer.ClassFileImporter;
import com.tngtech.archunit.core.importer.ImportOption;
import com.tngtech.archunit.lang.ArchRule;
import com.tngtech.archunit.lang.EvaluationResult;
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
          new String[] {"processhandle", "tests start no process"},
          new String[] {"writestring", "tests write no files"},
          new String[] {"printwriter", "tests write no files: no writer on a path"},
          new String[] {"formatter", "tests write no files: no writer on a path"},
          new String[] {"logging", "tests depend only on the allowlist"},
          new String[] {"urlfile", "tests depend only on the allowlist"},
          new String[] {"newoutputstream", "tests write no files"},
          new String[] {"serviceloader", "tests depend only on the allowlist"},
          new String[] {"methodref", "not even by method reference"},
          new String[] {"testfactory", "tests depend only on the allowlist"},
          new String[] {"extension", "tests depend only on the allowlist"},
          new String[] {"obsread", "tests read no file but the observability registry"},
          new String[] {"httpfile", "tests write no files: no file body handler"},
          new String[] {"tofile", "tests write no files: no file body handler"},
          new String[] {"callmain", "tests call no main method"});

  @Test
  void theRealTestsStayInsideTheAllowlist() {
    JavaClasses tests =
        new ClassFileImporter()
            .withImportOption(new ImportOption.OnlyIncludeTests())
            .withImportOption(location -> !location.contains("/archfixtures/"))
            .importPackages("service");
    assertTrue(tests.size() > 5, "the test classes were not imported");
    for (ArchRule rule : TestPurity.rules("service..")) {
      EvaluationResult result = rule.evaluate(tests);
      assertFalse(
          result.hasViolation(),
          rule.getDescription() + ": " + result.getFailureReport().getDetails());
    }
    tests.stream()
        .filter(c -> c.getPackageName().equals("service.architecture"))
        .forEach(c ->
            assertTrue(
                TestPurity.isRuleClass(c),
                c.getName() + " is in the architecture zone but is not a pinned rule class"));
  }

  @Test
  void theRealMainCodeWritesNoFilesAndNeverExits() {
    JavaClasses main =
        new ClassFileImporter()
            .withImportOption(new ImportOption.DoNotIncludeTests())
            .importPackages("service");
    assertTrue(main.size() > 5, "the main classes were not imported");
    for (ArchRule rule : TestPurity.mainRules("service..")) {
      EvaluationResult result = rule.evaluate(main);
      assertFalse(
          result.hasViolation(),
          rule.getDescription() + ": " + result.getFailureReport().getDetails());
    }
  }

  @Test
  void everyPlantedMainViolationIsCaught() {
    JavaClasses fixtures =
        new ClassFileImporter().importPackages("service.archfixtures.mainpurity");
    for (String family :
        List.of(
            "filewrite",
            "exit",
            "halt",
            "process",
            "printstream",
            "fileclass",
            "reflect",
            "sysset",
            "classloader",
            "filechannel",
            "jshell",
            "attach",
            "jdi",
            "javatools",
            "toolprovider",
            "management",
            "foreign",
            "modulelayer",
            "serviceloader",
            "hook")) {
      boolean caught = false;
      for (ArchRule rule : TestPurity.mainRules("service.archfixtures.mainpurity." + family)) {
        if (rule.evaluate(fixtures).hasViolation()) {
          caught = true;
        }
      }
      assertTrue(caught, "main-code family " + family + " must violate a main rule");
    }
  }

  @Test
  void exemptionsAreByFullyQualifiedNameNeverByPackage() {
    JavaClasses fixtures = new ClassFileImporter().importPackages("service.archfixtures.tests");
    assertTrue(fixtures.size() > 5, "the fixtures were not imported");
    fixtures.forEach(c -> {
      assertFalse(TestPurity.isRuleClass(c), c.getName() + " must not be a rule class");
      assertFalse(TestPurity.isRegistryReader(c), c.getName() + " must not be the reader");
    });
    assertTrue(
        TestPurity.isRuleClass(new ClassFileImporter().importClass(TestPurity.class)),
        "the pinned rule class is exempt");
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
