package service.archfixtures.mainpurity.management

/** A planted violation: the rule that names this family must go red on it. */
fun bean(): Any =
    java.lang.management.ManagementFactory
        .getRuntimeMXBean()
