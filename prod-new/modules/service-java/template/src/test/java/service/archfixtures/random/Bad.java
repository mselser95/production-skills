package service.archfixtures.random;

/** Planted violation: never executed, only imported as bytecode by PurityNegativeTest. */
public final class Bad {
  int roll() {
    return new java.util.Random().nextInt();
  }
}
