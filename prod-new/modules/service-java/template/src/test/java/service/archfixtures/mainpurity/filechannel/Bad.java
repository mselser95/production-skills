package service.archfixtures.mainpurity.filechannel;

/**
 * Planted violation in MAIN-style code: never executed, only imported as bytecode by
 * TestPurityTest.
 */
public final class Bad {
  public java.nio.channels.FileChannel open(java.nio.file.Path p) throws java.io.IOException {
    return java.nio.channels.FileChannel.open(p);
  }
}
