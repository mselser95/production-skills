package service.archfixtures.mainpurity.reflect

/** A planted violation: the rule that names this family must go red on it. */
fun load(): Any = Class.forName("service.core.Ledger")
