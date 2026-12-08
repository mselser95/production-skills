package service.archfixtures.mainpurity.jdi;

/**
 * Planted violation in MAIN-style code: never executed, only imported as bytecode by
 * TestPurityTest.
 */
public final class Bad {
  public Object connect() {
    return com.sun.jdi.Bootstrap.virtualMachineManager();
  }
}
