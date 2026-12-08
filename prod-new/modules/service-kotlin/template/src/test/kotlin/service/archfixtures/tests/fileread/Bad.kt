package service.archfixtures.tests.fileread

/** A planted violation: the rule that names this family must go red on it. */
fun load(): String =
    java.nio.file.Files
        .readString(
            java.nio.file.Path
                .of("x"),
        )
