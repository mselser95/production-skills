package service.archfixtures.tests.halt;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  public static void main(String[] args) {
    Runtime.getRuntime().halt(0);
  }
}
