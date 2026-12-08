package service.archfixtures.tests.urlfile;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Object url() throws java.io.IOException {
    return java.net.URI.create("file:///x").toURL().openStream();
  }
}
