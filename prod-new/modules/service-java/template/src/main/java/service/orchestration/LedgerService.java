package service.orchestration;

import java.util.Locale;
import service.core.Decision;
import service.core.Event;
import service.core.Ledger;
import service.core.Outcome;

/**
 * The single writer: decides with the pure core, journals BEFORE advancing the state, then reports.
 * A failing journal leaves the state untouched. It owns the idempotency index (the most recent
 * {@code window} applied ids): the index is read and written under the same lock as the apply, and
 * an id enters it only AFTER the journal append, so a failed append is retryable and a crash
 * between the append and the index update is repaired by {@link #recover}, which rebuilds the index
 * from the journal (the journal is the source of truth).
 */
public final class LedgerService {
  /** Default idempotency window: ids remembered, oldest evicted first. */
  public static final int DEFAULT_WINDOW = 100_000;

  private final EventStore store;
  private final Telemetry telemetry;
  private final SeenWindow seen;
  private Ledger ledger = Ledger.empty();
  private boolean unrecovered;
  private boolean recovered;
  private boolean used;

  public LedgerService(EventStore store, Telemetry telemetry) {
    this(store, telemetry, DEFAULT_WINDOW);
  }

  public LedgerService(EventStore store, Telemetry telemetry, int window) {
    this.store = store;
    this.telemetry = telemetry;
    this.seen = new SeenWindow(window);
  }

  /**
   * Rebuilds the balance and the window from the journaled events, oldest first, on a fresh
   * service: each is replayed as APPLIED (the journal is the truth: an event in it was applied
   * live, so it is not re-judged against the window), nothing is appended again. The rebuilt
   * balance is published once at the end. An entry the core refuses (an invalid event, or a
   * withdrawal or deposit the balance could not have taken) means the journal is corrupt: this
   * throws {@link IllegalStateException} naming the entry, and the service then refuses every
   * command instead of serving a ledger rebuilt from part of the journal.
   */
  public synchronized void recover(Iterable<Event> journaled) {
    if (used || recovered) {
      // folding a journal onto existing state would double the balance: refuse, do not reset
      throw new IllegalStateException(
          "recover runs once, on a fresh service, before the first command");
    }
    used = true;
    int index = 0;
    for (Event e : journaled) {
      Decision d = ledger.decide(e, false);
      if (d.outcome() != Outcome.APPLIED) {
        unrecovered = true;
        throw new IllegalStateException(
            "corrupt journal: entry " + index + " (id=" + e.id() + ") replays as " + d.outcome());
      }
      ledger = d.next();
      seen.refresh(e.id());
      index++;
    }
    recovered = true;
    telemetry.balance(ledger.balance());
  }

  /** Applies one event; the whole command runs in one span named svc.deposit or svc.withdraw. */
  public synchronized Outcome apply(Event event) {
    requireRecovered();
    used = true;
    String command = event.kind().name().toLowerCase(Locale.ROOT);
    return telemetry.span(
        "svc." + command,
        () -> {
          Decision decision = ledger.decide(event, seen.contains(event.id()));
          if (decision.outcome() == Outcome.APPLIED) {
            store.append(event);
            ledger = decision.next();
            seen.add(event.id());
            telemetry.balance(ledger.balance());
          }
          telemetry.command(command, decision.outcome());
          return decision.outcome();
        });
  }

  /**
   * Readiness: true only once {@link #recover} has succeeded (false before it and after a failure).
   */
  public synchronized boolean recovered() {
    return recovered && !unrecovered;
  }

  /** Why the service is not ready, for the readiness body. */
  public synchronized String notReadyReason() {
    return unrecovered ? "recovery failed" : recovered ? "" : "recovering";
  }

  synchronized java.util.List<String> seenIds() {
    return seen.ids();
  }

  public synchronized long balance() {
    requireRecovered();
    return ledger.balance();
  }

  private void requireRecovered() {
    if (unrecovered) {
      throw new IllegalStateException(
          "recovery from the journal failed: the service must not serve");
    }
  }
}
