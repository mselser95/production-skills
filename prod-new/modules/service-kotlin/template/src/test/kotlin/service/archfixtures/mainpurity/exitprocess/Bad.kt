package service.archfixtures.mainpurity.exitprocess

import kotlin.system.exitProcess

/** A planted violation: the rule that names this family must go red on it. */
fun stop(): Nothing = exitProcess(1)
