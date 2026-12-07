package service.archfixtures.invoke;

/** Planted violation: never executed, only imported as bytecode by PurityNegativeTest. */
public final class Bad {
  Object lookup() {
    return java.lang.invoke.MethodHandles.lookup();
  }
}
