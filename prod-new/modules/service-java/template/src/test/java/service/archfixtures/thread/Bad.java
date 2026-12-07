package service.archfixtures.thread;

/** Planted violation: never executed, only imported as bytecode by PurityNegativeTest. */
public final class Bad {
  void nap() throws InterruptedException {
    Thread.sleep(1);
  }
}
