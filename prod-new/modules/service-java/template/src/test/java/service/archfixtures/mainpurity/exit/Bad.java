package service.archfixtures.mainpurity.exit;

/**
 * Planted violation in MAIN-style code: never executed, only imported as bytecode by
 * TestPurityTest.
 */
public final class Bad {
  public void stop() {
    System.exit(0);
  }
}
