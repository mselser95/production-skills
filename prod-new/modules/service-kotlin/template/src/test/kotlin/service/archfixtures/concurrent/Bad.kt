package service.archfixtures.concurrent

/** A planted violation: the rule that names this family must go red on it. */
fun counter(): Any =
    java.util.concurrent.atomic
        .AtomicLong()
