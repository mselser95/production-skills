package service.archfixtures.collectionstate;

import java.util.HashSet;
import java.util.Set;

/** Planted violation: never executed, only imported as bytecode by PurityNegativeTest. */
public final class Bad {
  private final Set<String> seen = new HashSet<>();

  boolean has(String id) {
    return seen.contains(id);
  }
}
