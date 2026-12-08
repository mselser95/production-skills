package service.orchestration

import service.core.Event
import service.core.Ledger
import service.core.Outcome
import java.util.Locale

/**
 * The single writer: decides with the pure core, journals BEFORE advancing the state, then reports.
 * A failing journal leaves the state untouched.
 */
class LedgerService(
    private val store: EventStore,
    private val telemetry: Telemetry,
) {
    private var ledger: Ledger = Ledger.empty()

    /** Applies one event; the whole command runs in one span named svc.deposit or svc.withdraw. */
    @Synchronized
    fun apply(event: Event): Outcome {
        val command = event.kind.name.lowercase(Locale.ROOT)
        return telemetry.span("svc.$command") {
            val decision = ledger.decide(event)
            if (decision.outcome == Outcome.APPLIED) {
                store.append(event)
                ledger = decision.next
                telemetry.balance(ledger.balance)
            }
            telemetry.command(command, decision.outcome)
            decision.outcome
        }
    }

    @Synchronized
    fun balance(): Long = ledger.balance
}
