package service.archfixtures.tests.channel;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Object open() throws java.io.IOException {
    return java.nio.channels.FileChannel.open(java.nio.file.Path.of("x"));
  }
}
