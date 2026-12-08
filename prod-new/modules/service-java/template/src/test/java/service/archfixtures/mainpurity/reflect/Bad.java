package service.archfixtures.mainpurity.reflect;

/**
 * Planted violation in MAIN-style code: never executed, only imported as bytecode by
 * TestPurityTest.
 */
public final class Bad {
  public Class<?> load() throws ClassNotFoundException {
    return Class.forName("java.lang.String");
  }
}
