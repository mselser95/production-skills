package service.archfixtures.mainpurity.attach;

/**
 * Planted violation in MAIN-style code: never executed, only imported as bytecode by
 * TestPurityTest.
 */
public final class Bad {
  public void attach() throws Exception {
    com.sun.tools.attach.VirtualMachine vm = com.sun.tools.attach.VirtualMachine.attach("1");
    vm.loadAgent("agent.jar");
    vm.detach();
  }
}
