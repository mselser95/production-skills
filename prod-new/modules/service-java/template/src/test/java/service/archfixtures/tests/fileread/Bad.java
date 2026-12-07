package service.archfixtures.tests.fileread;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  String read() throws java.io.IOException {
    return java.nio.file.Files.readString(
        java.nio.file.Path.of("src/main/java/service/core/Ledger.java"));
  }
}
