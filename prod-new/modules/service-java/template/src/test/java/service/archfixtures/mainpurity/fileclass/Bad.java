package service.archfixtures.mainpurity.fileclass;

/**
 * Planted violation in MAIN-style code: never executed, only imported as bytecode by
 * TestPurityTest.
 */
public final class Bad {
  public java.io.File file() {
    return new java.io.File("x");
  }
}
