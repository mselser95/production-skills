package service.archfixtures.tests.stdout;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  void say() {
    System.out.println("x");
  }
}
