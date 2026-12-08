package service.archfixtures.tests.processhandle;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Object me() {
    return ProcessHandle.current();
  }
}
