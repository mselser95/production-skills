package service.archfixtures.tests.extension;

/** Planted violation: never executed, only imported as bytecode by TestPurityTest. */
public final class Bad {
  Object ext() {
    return org.junit.jupiter.api.extension.ExecutionCondition.class;
  }
}
