package service.archfixtures.mainpurity.sysset

/** A planted violation: the rule that names this family must go red on it. */
fun set(): Any? = System.setProperty("a", "b")
