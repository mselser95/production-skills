package service.archfixtures.tests.formatter;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Object formatter() throws java.io.IOException {
    return new java.util.Formatter(
        "x", java.nio.charset.StandardCharsets.UTF_8, java.util.Locale.ROOT);
  }
}
