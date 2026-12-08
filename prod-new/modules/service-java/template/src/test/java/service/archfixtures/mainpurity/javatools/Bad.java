package service.archfixtures.mainpurity.javatools;

/**
 * Planted violation in MAIN-style code: never executed, only imported as bytecode by
 * TestPurityTest.
 */
public final class Bad {
  public Object compiler() {
    return javax.tools.ToolProvider.getSystemJavaCompiler();
  }
}
