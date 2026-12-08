package service.archfixtures.tests.getenv;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Object env() {
    return System.getenv();
  }
}
