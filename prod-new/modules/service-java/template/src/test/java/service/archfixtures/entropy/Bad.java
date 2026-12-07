package service.archfixtures.entropy;

/** Planted violation: never executed, only imported as bytecode by PurityNegativeTest. */
public final class Bad {
  int roll() {
    return new Object().hashCode();
  }
}
