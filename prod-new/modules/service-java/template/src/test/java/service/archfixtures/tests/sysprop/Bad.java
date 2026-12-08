package service.archfixtures.tests.sysprop;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  String dir() {
    return System.getProperty("user.dir");
  }
}
