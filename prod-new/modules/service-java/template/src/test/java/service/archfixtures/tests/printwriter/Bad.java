package service.archfixtures.tests.printwriter;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Object writer() throws java.io.IOException {
    return new java.io.PrintWriter("x", java.nio.charset.StandardCharsets.UTF_8);
  }
}
