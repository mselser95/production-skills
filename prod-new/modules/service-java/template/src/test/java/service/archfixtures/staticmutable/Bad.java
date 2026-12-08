package service.archfixtures.staticmutable;

/** Planted violation: never executed, only imported as bytecode by PurityNegativeTest. */
public final class Bad {
  static int counter;
  static final java.util.List<String> LOG = new java.util.ArrayList<>();
}
