package service.archfixtures.mainpurity.classloader;

/**
 * Planted violation in MAIN-style code: never executed, only imported as bytecode by
 * TestPurityTest.
 */
public final class Bad {
  public ClassLoader loader() {
    return ClassLoader.getSystemClassLoader();
  }
}
