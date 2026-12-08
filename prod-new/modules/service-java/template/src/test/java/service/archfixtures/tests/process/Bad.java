package service.archfixtures.tests.process;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Object spawn() {
    return new ProcessBuilder("x");
  }
}
