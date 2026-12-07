package service.archfixtures.clock;

/** Planted violation: never executed, only imported as bytecode by PurityNegativeTest. */
public final class Bad {
  java.time.Instant now() {
    return java.time.Instant.now();
  }
}
