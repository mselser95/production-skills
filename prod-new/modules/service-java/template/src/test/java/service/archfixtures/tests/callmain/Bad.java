package service.archfixtures.tests.callmain;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  public static void run() throws java.io.IOException {
    service.shell.Main.main(new String[0]);
  }
}
