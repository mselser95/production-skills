package service.archfixtures.tests.newoutputstream;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Object out() throws java.io.IOException {
    return java.nio.file.Files.newOutputStream(java.nio.file.Path.of("x"));
  }
}
