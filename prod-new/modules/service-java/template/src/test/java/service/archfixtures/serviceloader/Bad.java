package service.archfixtures.serviceloader;

/** Planted violation: never executed, only imported as bytecode by PurityNegativeTest. */
public final class Bad {
  Object services() {
    return java.util.ServiceLoader.load(Object.class);
  }
}
