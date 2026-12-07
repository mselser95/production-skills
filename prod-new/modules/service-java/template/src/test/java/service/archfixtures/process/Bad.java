package service.archfixtures.process;

/** Planted violation: never executed, only imported as bytecode by PurityNegativeTest. */
public final class Bad {
  Object spawn() {
    return new ProcessBuilder();
  }
}
