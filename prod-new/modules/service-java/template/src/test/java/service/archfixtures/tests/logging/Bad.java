package service.archfixtures.tests.logging;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Object handler() throws java.io.IOException {
    return new java.util.logging.FileHandler("x");
  }
}
