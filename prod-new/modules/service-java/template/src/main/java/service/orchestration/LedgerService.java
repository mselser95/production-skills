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
  // recovered and unrecovered each flip at most once and never back: once recover has finished, the
  // service's state is final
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
   * command instead of serving a ledger rebuilt from part of the journal. The service FAILS CLOSED:
   * {@link #apply} and {@link #balance} throw {@link NotServingException} unless recovery has
   * SUCCEEDED, and a failure INSIDE the fold leaves the service not serving for good. A second call
   * throws before touching anything: a recovered service stays recovered, a failed one stays
   * failed.
   */
  public synchronized void recover(Iterable<Event> journaled) {
    if (used) {
      // thrown BEFORE any state change: a second call leaves the service exactly as it was
      // (recovered stays
      // recovered, failed stays failed); folding a journal onto existing state would double the
      // balance
      throw new IllegalStateException("recover runs once, on a fresh service, before any command");
    }
    used = true;
    boolean ok = false;
    try {
      int index = 0;
      for (Event e : journaled) {
        Decision d = ledger.decide(e, false);
        if (d.outcome() != Outcome.APPLIED) {
          throw new IllegalStateException(
              "corrupt journal: entry " + index + " (id=" + e.id() + ") replays as " + d.outcome());
        }
        ledger = d.next();
        seen.refresh(e.id());
        index++;
      }
      telemetry.balance(ledger.balance());
      ok = true;
      recovered = true;
    } finally {
      if (!ok) {
        // a failure INSIDE the fold leaves the service not serving, for good
        unrecovered = true;
      }
    }
  }

  /** Applies one event; the whole command runs in one span named svc.deposit or svc.withdraw. */
  public synchronized Outcome apply(Event event) {
    requireRecovered();
    String command = event.kind().name().toLowerCase(Locale.ROOT);
    return telemetry.span(
        "svc." + command,
        () -> {
          Decision decision = ledger.decide(event, seen.contains(event.id()));
          if (decision.outcome() == Outcome.APPLIED) {
            try {
              store.append(event);
            } catch (RuntimeException e) {
              // the journal's exception is the one the caller must see: a failing counter is
              // attached to it, never in its place
              try {
                telemetry.commandFailed(command);
              } catch (RuntimeException t) {
                e.addSuppressed(t);
              }
              throw e;
            }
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
    if (!recovered || unrecovered) {
      // fail closed: an empty ledger and an empty window are not a state to serve from
      throw new NotServingException(
          unrecovered ? "recovery from the journal failed" : "recovery has not completed");
    }
  }
}
