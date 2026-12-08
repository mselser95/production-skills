package service.archfixtures.mainpurity.jshell;

/**
 * Planted violation in MAIN-style code: never executed, only imported as bytecode by
 * TestPurityTest.
 */
public final class Bad {
  public java.util.List<?> run() {
    try (jdk.jshell.JShell shell = jdk.jshell.JShell.create()) {
      return shell.eval("1");
    }
  }
}
