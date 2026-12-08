package service.archfixtures.mainpurity.printstream;

/**
 * Planted violation in MAIN-style code: never executed, only imported as bytecode by
 * TestPurityTest.
 */
public final class Bad {
  public java.io.PrintStream open(String target) throws java.io.IOException {
    return new java.io.PrintStream(target, java.nio.charset.StandardCharsets.UTF_8);
  }
}
