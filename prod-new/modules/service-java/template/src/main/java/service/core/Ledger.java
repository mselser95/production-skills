package service.core;

/**
 * Units ledger: an immutable value holding ONLY the balance. Deciding an event never mutates it and
 * never performs I/O, so the rules (conservation, no overdraft, idempotency) are testable without a
 * process. Whether an id was already applied is not the ledger's memory: the caller owns the
 * (bounded) index of seen ids and passes the answer in, so a ledger costs O(1) however many events
 * it has absorbed.
 */
public record Ledger(long balance) {
  private static final Ledger EMPTY = new Ledger(0L);

  /** A balance is never negative. */
  public Ledger {
    if (balance < 0) {
      throw new IllegalArgumentException("balance must not be negative");
    }
  }

  public static Ledger empty() {
    return EMPTY;
  }

  /**
   * Decides one event against this ledger; {@code alreadySeen} says whether the caller's index
   * holds the event's id. A balance that would overflow is a rejection.
   */
  public Decision decide(Event event, boolean alreadySeen) {
    if (!event.valid()) {
      return new Decision(Outcome.INVALID, this);
    }
    if (alreadySeen) {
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
    return new Decision(Outcome.APPLIED, new Ledger(next));
  }
}
