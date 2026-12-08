package service.archfixtures.system;

/** Planted violation: never executed, only imported as bytecode by PurityNegativeTest. */
public final class Bad {
  java.util.Map<String, String> env() {
    return System.getenv();
  }
}
