package service.archfixtures.tests.invoke

/** A planted violation: the rule that names this family must go red on it. */
fun lookup(): Any =
    java.lang.invoke.MethodHandles
        .lookup()
