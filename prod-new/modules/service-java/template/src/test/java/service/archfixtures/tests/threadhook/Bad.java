package service.archfixtures.tests.threadhook;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Object stacks() {
    return Thread.getAllStackTraces();
  }
}
