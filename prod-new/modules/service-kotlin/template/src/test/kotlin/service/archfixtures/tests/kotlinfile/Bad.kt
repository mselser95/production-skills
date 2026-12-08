package service.archfixtures.tests.kotlinfile

/** A planted violation: the rule that names this family must go red on it. */
fun load(): String = java.io.File("x").readText()
