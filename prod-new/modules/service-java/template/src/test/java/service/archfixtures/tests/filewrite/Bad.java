package service.archfixtures.tests.filewrite;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  java.nio.file.Path write() throws java.io.IOException {
    return java.nio.file.Files.writeString(java.nio.file.Path.of("x"), "y");
  }
}
