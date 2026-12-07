package service.archfixtures.tests.management;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Object bean() {
    return java.lang.management.ManagementFactory.getRuntimeMXBean();
  }
}
