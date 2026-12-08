package service.archfixtures.tests.threadhook

/** A planted violation: the rule that names this family must go red on it. */
fun threads(): Any = Thread.getAllStackTraces()
