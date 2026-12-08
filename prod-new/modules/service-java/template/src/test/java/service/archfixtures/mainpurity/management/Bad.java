package service.archfixtures.mainpurity.management;

/**
 * Planted violation in MAIN-style code: never executed, only imported as bytecode by
 * TestPurityTest.
 */
public final class Bad {
  public Object beans() {
    return java.lang.management.ManagementFactory.getPlatformMBeanServer();
  }
}
