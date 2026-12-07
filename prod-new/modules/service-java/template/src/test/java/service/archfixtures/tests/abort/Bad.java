package service.archfixtures.tests.abort;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Object abort() {
    return new org.opentest4j.TestAbortedException("x");
  }
}
