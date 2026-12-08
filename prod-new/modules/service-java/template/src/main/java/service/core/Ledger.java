package service.core;

import java.util.HashSet;
import java.util.Set;

/**
 * Units ledger: an immutable value. Deciding an event never mutates it and never performs I/O, so
 * the rules (conservation, no overdraft, idempotency) are testable without a process.
 */
public final class Ledger {
  private static final Ledger EMPTY = new Ledger(0L, Set.of());

  private final long balance;
  private final Set<String> seen;

  private Ledger(long balance, Set<String> seen) {
    this.balance = balance;
    this.seen = seen;
  }

  public static Ledger empty() {
    return EMPTY;
  }

  public long balance() {
    return balance;
  }

  public boolean has(String id) {
    return seen.contains(id);
  }

  /** Decides one event against this ledger. A balance that would overflow is a rejection. */
  public Decision decide(Event event) {
    if (!event.valid()) {
      return new Decision(Outcome.INVALID, this);
    }
    if (seen.contains(event.id())) {
      return new Decision(Outcome.DUPLICATE, this);
    }
    long next;
    if (event.kind() == Event.Kind.DEPOSIT) {
      if (balance > Long.MAX_VALUE - event.amount()) {
        return new Decision(Outcome.REJECTED, this);
      }
      next = balance + event.amount();
    } else {
      if (balance < event.amount()) {
        return new Decision(Outcome.REJECTED, this);
      }
      next = balance - event.amount();
    }
    Set<String> ids = new HashSet<>(seen);
    ids.add(event.id());
    return new Decision(Outcome.APPLIED, new Ledger(next, Set.copyOf(ids)));
  }
}
