package service.archfixtures.mainpurity.process;

/**
 * Planted violation in MAIN-style code: never executed, only imported as bytecode by
 * TestPurityTest.
 */
public final class Bad {
  public Object spawn() throws java.io.IOException {
    return new ProcessBuilder("true").start();
  }
}
