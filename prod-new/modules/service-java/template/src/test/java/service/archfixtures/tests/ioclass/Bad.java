package service.archfixtures.tests.ioclass;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Object file() {
    return new java.io.File("x");
  }
}
