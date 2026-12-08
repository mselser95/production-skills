package service.core;

/** One ledger command with a caller-chosen id: the id makes a re-delivery harmless. */
public record Event(String id, Kind kind, long amount) {

  /** The two commands the ledger knows. */
  public enum Kind {
    DEPOSIT,
    WITHDRAW
  }

  public static final int MAX_ID_LENGTH = 64;

  /** An event is admissible when its id is bounded and non-empty and its amount is positive. */
  public boolean valid() {
    return !id.isEmpty() && id.length() <= MAX_ID_LENGTH && amount > 0;
  }
}
