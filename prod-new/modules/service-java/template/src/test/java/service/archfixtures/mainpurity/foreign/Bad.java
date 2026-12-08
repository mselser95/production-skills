package service.archfixtures.mainpurity.foreign;

/**
 * Planted violation in MAIN-style code: never executed, only imported as bytecode by
 * TestPurityTest.
 */
public final class Bad {
  public Object arena() {
    return java.lang.foreign.Arena.global();
  }
}
