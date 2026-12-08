package service.archfixtures.random

/** A planted violation: the rule that names this family must go red on it. */
fun roll(): Int = java.util.Random().nextInt()
