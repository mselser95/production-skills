package service.archfixtures.tests.obsread;

/** Planted violation: a class with the registry reader's simple name that reads a file. */
public final class ObservabilityContractTest {
  String read() throws java.io.IOException {
    return java.nio.file.Files.readString(java.nio.file.Path.of("x"));
  }
}
