package service.archfixtures.mainpurity.process

/** A planted violation: the rule that names this family must go red on it. */
fun spawn(): Any = ProcessBuilder("true")
