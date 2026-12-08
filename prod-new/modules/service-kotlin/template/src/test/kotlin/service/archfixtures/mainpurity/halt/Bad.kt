package service.archfixtures.mainpurity.halt

/** A planted violation: the rule that names this family must go red on it. */
fun stop() = Runtime.getRuntime().halt(1)
