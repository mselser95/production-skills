package service.archfixtures.recordarray;

/** Planted violation: never executed, only imported as bytecode by PurityNegativeTest. */
public final class Bad {
  static final Holder HOLDER = new Holder();

  static final class Holder {
    final int[] data = new int[1];
  }
}
