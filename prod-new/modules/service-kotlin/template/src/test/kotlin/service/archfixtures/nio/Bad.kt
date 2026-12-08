package service.archfixtures.nio

/** A planted violation: the rule that names this family must go red on it. */
fun present(): Boolean =
    java.nio.file.Files
        .exists(
            java.nio.file.Path
                .of("x"),
        )
