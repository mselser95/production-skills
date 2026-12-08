package service.archfixtures.tests.getresource;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Object res() {
    return Bad.class.getResourceAsStream("/x");
  }
}
