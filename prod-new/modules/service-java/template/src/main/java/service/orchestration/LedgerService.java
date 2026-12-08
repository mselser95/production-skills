package service.orchestration;

import java.util.Locale;
import service.core.Decision;
import service.core.Event;
import service.core.Ledger;
import service.core.Outcome;

/**
 * The single writer: decides with the pure core, journals BEFORE advancing the state, then reports.
 * A failing journal leaves the state untouched.
 */
public final class LedgerService {
  private final EventStore store;
  private final Telemetry telemetry;
  private Ledger ledger = Ledger.empty();

  public LedgerService(EventStore store, Telemetry telemetry) {
    this.store = store;
    this.telemetry = telemetry;
  }

  /** Applies one event; the whole command runs in one span named svc.deposit or svc.withdraw. */
  public synchronized Outcome apply(Event event) {
    String command = event.kind().name().toLowerCase(Locale.ROOT);
    return telemetry.span(
        "svc." + command,
        () -> {
          Decision decision = ledger.decide(event);
          if (decision.outcome() == Outcome.APPLIED) {
            store.append(event);
            ledger = decision.next();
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
