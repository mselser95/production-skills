package service.archfixtures.io;

/** Planted violation: never executed, only imported as bytecode by PurityNegativeTest. */
public final class Bad {
  Object file() {
    return new java.io.File("x");
  }
}
