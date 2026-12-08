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
   * service: each is decided by the core exactly as it was live, nothing is appended again. The
   * rebuilt balance is published once at the end.
   */
  public synchronized void recover(Iterable<Event> journaled) {
    for (Event e : journaled) {
      Decision d = ledger.decide(e, seen.contains(e.id()));
      if (d.outcome() == Outcome.APPLIED) {
        ledger = d.next();
        seen.add(e.id());
      }
    }
    telemetry.balance(ledger.balance());
  }

  /** Applies one event; the whole command runs in one span named svc.deposit or svc.withdraw. */
  public synchronized Outcome apply(Event event) {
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

  public synchronized long balance() {
    return ledger.balance();
  }
}
