package service.archfixtures.mainpurity.serviceloader

/** A planted violation: the rule that names this family must go red on it. */
fun services(): Any = java.util.ServiceLoader.load(Runnable::class.java)
