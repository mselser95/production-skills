package service.archfixtures.tests.testfactory;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Object factory() {
    return org.junit.jupiter.api.TestFactory.class;
  }
}
