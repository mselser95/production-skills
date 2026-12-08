package service.archfixtures.mainpurity.kotlinio

/** A planted violation: the rule that names this family must go red on it. */
fun save() = java.io.File("x").writeText("y")
