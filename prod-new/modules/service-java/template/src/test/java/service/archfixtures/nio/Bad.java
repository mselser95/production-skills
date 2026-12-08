package service.archfixtures.nio;

/** Planted violation: never executed, only imported as bytecode by PurityNegativeTest. */
public final class Bad {
  boolean has() {
    return java.nio.file.Files.exists(java.nio.file.Path.of("x"));
  }
}
