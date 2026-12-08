package service.archfixtures.concurrent;

/** Planted violation: never executed, only imported as bytecode by PurityNegativeTest. */
public final class Bad {
  Object pool() {
    return java.util.concurrent.Executors.newFixedThreadPool(1);
  }
}
