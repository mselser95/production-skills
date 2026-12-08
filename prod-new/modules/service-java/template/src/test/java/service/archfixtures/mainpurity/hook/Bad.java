package service.archfixtures.mainpurity.hook;

/**
 * Planted violation in MAIN-style code: never executed, only imported as bytecode by
 * TestPurityTest.
 */
public final class Bad {
  public void hook() {
    Runtime.getRuntime().addShutdownHook(new Thread(() -> {}));
  }
}
