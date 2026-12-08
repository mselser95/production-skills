package service.archfixtures.tests.exit;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  public static void main(String[] args) {
    System.exit(0);
  }
}
