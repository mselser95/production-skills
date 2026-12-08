package service.archfixtures.tests.abort

/** A planted violation: the rule that names this family must go red on it. */
fun abort(): Nothing = throw org.opentest4j.TestAbortedException("skip")
