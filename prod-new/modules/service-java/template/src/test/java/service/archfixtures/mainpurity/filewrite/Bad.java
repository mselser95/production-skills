package service.archfixtures.mainpurity.filewrite;

/**
 * Planted violation in MAIN-style code: never executed, only imported as bytecode by
 * TestPurityTest.
 */
public final class Bad {
  public void write() throws java.io.IOException {
    java.nio.file.Files.writeString(java.nio.file.Path.of("x"), "y");
  }
}
