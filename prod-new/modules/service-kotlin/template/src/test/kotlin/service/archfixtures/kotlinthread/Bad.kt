package service.archfixtures.kotlinthread

import kotlin.concurrent.thread

/** A planted violation: the rule that names this family must go red on it. */
fun spawn(): Thread = thread { }
