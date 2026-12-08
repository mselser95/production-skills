package service.archfixtures.tests.reflect

/** A planted violation: the rule that names this family must go red on it. */
fun methods(): Any = Any::class.java.getDeclaredMethods()
