package service.archfixtures.tests.sysprop

/** A planted violation: the rule that names this family must go red on it. */
fun prop(): String? = System.getProperty("user.dir")
