package service.archfixtures.mainpurity.halt;

/**
 * Planted violation in MAIN-style code: never executed, only imported as bytecode by
 * TestPurityTest.
 */
public final class Bad {
  public void stop() {
    Runtime.getRuntime().halt(0);
  }
}
