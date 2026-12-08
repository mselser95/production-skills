package service.archfixtures.mainpurity.files

/** A planted violation: the rule that names this family must go red on it. */
fun save() =
    java.nio.file.Files
        .writeString(
            java.nio.file.Path
                .of("x"),
            "y",
        )
