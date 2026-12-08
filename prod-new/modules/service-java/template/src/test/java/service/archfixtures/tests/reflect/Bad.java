package service.archfixtures.tests.reflect;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Object call(java.lang.reflect.Method m) throws Exception {
    return m.invoke(null);
  }
}
