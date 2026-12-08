package service.archfixtures.tests.serviceloader;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Object load() {
    return java.util.ServiceLoader.load(Runnable.class);
  }
}
