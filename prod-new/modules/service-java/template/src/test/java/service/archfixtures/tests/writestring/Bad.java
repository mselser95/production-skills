package service.archfixtures.tests.writestring;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  void write() throws java.io.IOException {
    java.nio.file.Files.writeString(java.nio.file.Path.of("x"), "y");
  }
}
