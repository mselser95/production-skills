package service.archfixtures.tests.assume;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  void assume() {
    org.junit.jupiter.api.Assumptions.assumeTrue(false);
  }
}
