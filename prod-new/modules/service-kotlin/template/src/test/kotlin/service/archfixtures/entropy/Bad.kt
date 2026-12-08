package service.archfixtures.entropy

/** A planted violation: the rule that names this family must go red on it. */
fun identity(o: Any): Int = o.hashCode()
