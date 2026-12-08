package service.archfixtures.mainpurity.serviceloader;

/**
 * Planted violation in MAIN-style code: never executed, only imported as bytecode by
 * TestPurityTest.
 */
public final class Bad {
  public Object services() {
    return java.util.ServiceLoader.load(Runnable.class);
  }
}
