package service.archfixtures.mainpurity.toolprovider;

/**
 * Planted violation in MAIN-style code: never executed, only imported as bytecode by
 * TestPurityTest.
 */
public final class Bad {
  public boolean javac() {
    return java.util.spi.ToolProvider.findFirst("javac").isPresent();
  }
}
