package service.archfixtures.mainpurity.modulelayer;

/**
 * Planted violation in MAIN-style code: never executed, only imported as bytecode by
 * TestPurityTest.
 */
public final class Bad {
  public Object layer() {
    return ModuleLayer.boot();
  }
}
