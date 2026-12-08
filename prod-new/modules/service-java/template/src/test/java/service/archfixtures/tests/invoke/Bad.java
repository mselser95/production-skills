package service.archfixtures.tests.invoke;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Object lookup() {
    return java.lang.invoke.MethodHandles.lookup();
  }
}
