package service.archfixtures.tests.httpfile;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Object handler() {
    return java.net.http.HttpResponse.BodyHandlers.ofFile(java.nio.file.Path.of("x"));
  }
}
