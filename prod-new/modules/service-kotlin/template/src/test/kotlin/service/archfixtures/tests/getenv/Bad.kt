package service.archfixtures.tests.getenv

/** A planted violation: the rule that names this family must go red on it. */
fun env(): Map<String, String> = System.getenv()
