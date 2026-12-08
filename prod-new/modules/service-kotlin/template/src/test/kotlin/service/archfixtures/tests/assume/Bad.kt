package service.archfixtures.tests.assume

/** A planted violation: the rule that names this family must go red on it. */
fun assume() =
    org.junit.jupiter.api.Assumptions
        .assumeTrue(false)
