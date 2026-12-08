package service.archfixtures.reflect;

/** Planted violation: never executed, only imported as bytecode by PurityNegativeTest. */
public final class Bad {
  Class<?> load() throws ClassNotFoundException {
    return Class.forName("x");
  }
}
