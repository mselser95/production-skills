package service.archfixtures.tests.methodref;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Runnable hook() {
    java.util.function.IntConsumer exit = System::exit;
    return () -> exit.accept(0);
  }
}
