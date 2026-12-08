package service.architecture

import com.tngtech.archunit.core.importer.ClassFileImporter
import com.tngtech.archunit.core.importer.ImportOption
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/** The purity rules must be able to fail: each planted family is caught by the rule that names it. */
class PurityNegativeTest {
    private val families =
        listOf(
            "clock" to "no clock",
            "random" to "allowlist",
            "system" to "allowlist",
            "process" to "allowlist",
            "thread" to "allowlist",
            "concurrent" to "allowlist",
            "reflect" to "no reflection",
            "invoke" to "allowlist",
            "serviceloader" to "allowlist",
            "io" to "allowlist",
            "nio" to "allowlist",
            "staticmutable" to "no static mutable",
            "entropy" to "no entropy",
            "dataarray" to "no array state",
            "collectionstate" to "no collection state",
            "exitprocess" to "allowlist",
            "kotlinthread" to "allowlist",
            "todo" to "allowlist",
            "jvmstatic" to "allowlist",
        )

    @Test
    fun everyViolationFamilyIsCaught() {
        val fixtures = ClassFileImporter().importPackages("service.archfixtures")
        for ((family, rule) in families) {
            val zone = "service.archfixtures.$family"
            val caught =
                CorePurity.rules(zone).any {
                    it.description.contains(rule) && it.evaluate(fixtures).hasViolation()
                }
            assertTrue(caught, "family $family must violate a rule named '$rule'")
        }
    }

    @Test
    fun theRealCoreViolatesNothing() {
        val core =
            ClassFileImporter()
                .withImportOption(ImportOption.Predefined.DO_NOT_INCLUDE_TESTS)
                .importPackages("service.core")
        for (rule in CorePurity.rules("service.core")) {
            assertFalse(rule.evaluate(core).hasViolation(), rule.description)
        }
    }
}
