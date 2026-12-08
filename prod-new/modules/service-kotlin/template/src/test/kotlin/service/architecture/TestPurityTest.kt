package service.architecture

import com.tngtech.archunit.core.importer.ClassFileImporter
import com.tngtech.archunit.core.importer.ImportOption
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/** The allowlists for test and main code run on the real classes (must pass) and on planted ones (must fail). */
class TestPurityTest {
    private val testFamilies =
        listOf(
            "exit" to "tests never exit",
            "halt" to "tests never exit",
            "sysprop" to "tests never exit",
            "getenv" to "tests never exit",
            "exitprocess" to "tests never exit",
            "forname" to "tests use no reflection",
            "reflect" to "tests use no reflection",
            "invoke" to "tests use no reflection",
            "abort" to "tests raise no abort",
            "assume" to "tests raise no abort",
            "filewrite" to "tests write no files",
            "process" to "tests start no process",
            "fileread" to "tests read no file but the observability registry",
            "stdout" to "no standard streams",
            "println" to "no standard streams",
            "threadhook" to "no thread hooks",
            "callmain" to "tests call no main method",
            "kotlinfile" to "tests depend only on the allowlist",
        )

    private val mainFamilies =
        listOf(
            "files" to "writes no file",
            "exit" to "writes no file and never exits",
            "halt" to "only in the pinned Main",
            "process" to "spawns no process",
            "reflect" to "loads no class by name",
            "printstream" to "builds no PrintStream",
            "kotlinio" to "depends only on the main-code allowlist",
            "sysset" to "rewires no system state",
            "serviceloader" to "depends only on the main-code allowlist",
            "management" to "depends only on the main-code allowlist",
            "exitprocess" to "writes no file and never exits",
            "println" to "standard streams only in the pinned Main",
        )

    @Test
    fun theRealTestsStayInsideTheAllowlist() {
        val tests =
            ClassFileImporter()
                .withImportOption(ImportOption.OnlyIncludeTests())
                .withImportOption { !it.contains("/archfixtures/") }
                .importPackages("service")
        assertTrue(tests.size > 5, "the test classes were not imported")
        for (rule in TestPurity.rules("service..")) {
            val result = rule.evaluate(tests)
            assertFalse(result.hasViolation(), rule.description + ": " + result.failureReport.details)
        }
        for (c in tests.filter { it.packageName == "service.architecture" }) {
            assertTrue(TestPurity.isRuleClass(c), c.name + " is in the architecture zone but not a pinned rule class")
        }
    }

    @Test
    fun theRealMainCodeWritesNoFilesAndNeverExits() {
        val main =
            ClassFileImporter()
                .withImportOption(ImportOption.DoNotIncludeTests())
                .importPackages("service.shell", "service.core", "service.orchestration")
        assertTrue(main.size > 5, "the main classes were not imported")
        for (rule in TestPurity.mainRules("service..")) {
            val result = rule.evaluate(main)
            assertFalse(result.hasViolation(), rule.description + ": " + result.failureReport.details)
        }
    }

    @Test
    fun everyPlantedMainViolationIsCaught() {
        val fixtures = ClassFileImporter().importPackages("service.archfixtures.mainpurity")
        assertTrue(fixtures.size > 5, "the fixtures were not imported")
        for ((family, rule) in mainFamilies) {
            val caught =
                TestPurity.mainRules("service.archfixtures.mainpurity.$family").any {
                    it.description.contains(rule) && it.evaluate(fixtures).hasViolation()
                }
            assertTrue(caught, "main family $family must violate a rule named '$rule'")
        }
    }

    @Test
    fun everyPlantedTestViolationIsCaught() {
        val fixtures = ClassFileImporter().importPackages("service.archfixtures.tests")
        assertTrue(fixtures.size > 5, "the fixtures were not imported")
        for ((family, rule) in testFamilies) {
            val caught =
                TestPurity.rules("service.archfixtures.tests.$family").any {
                    it.description.contains(rule) && it.evaluate(fixtures).hasViolation()
                }
            assertTrue(caught, "family $family must violate a rule named '$rule'")
        }
    }
}
