package service.archfixtures.tests.forname;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Class<?> load() throws ClassNotFoundException {
    return Class.forName("x");
  }
}
