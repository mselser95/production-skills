package service.archfixtures.tests.tofile;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Object file() {
    return java.nio.file.Path.of("x").toFile();
  }
}
