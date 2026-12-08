package service.orchestration

import service.core.Event
import service.core.Ledger
import service.core.Outcome
import java.util.Locale

/**
 * The single writer: decides with the pure core, journals BEFORE advancing the state, then reports. A failing
 * journal leaves the state untouched and is counted as a failed command before the exception propagates. The duplicate check, the journal append and the index update happen under one
 * lock. The journal is the source of truth: [recover] rebuilds the balance and the idempotency window from it, so a
 * crash between the append and the index update cannot apply an event twice.
 */
class LedgerService(
    private val store: EventStore,
    private val telemetry: Telemetry,
    idempotencyWindow: Int = DEFAULT_WINDOW,
) {
    private var ledger: Ledger = Ledger.empty()
    private val seen = SeenWindow(idempotencyWindow)

    /** Applies one event; the whole command runs in one span named svc.deposit or svc.withdraw. */
    @Synchronized
    fun apply(event: Event): Outcome {
        val command = event.kind.name.lowercase(Locale.ROOT)
        return telemetry.span("svc.$command") {
            val decision = ledger.decide(event, seen.contains(event.id))
            if (decision.outcome == Outcome.APPLIED) {
                try {
                    store.append(event)
                } catch (e: Exception) {
                    // the journal's exception is the one the caller must see: a failing counter is attached to it, never in its place
                    try {
                        telemetry.commandFailed(command)
                    } catch (t: Exception) {
                        e.addSuppressed(t)
                    }
                    throw e
                }
                ledger = decision.next
                seen.add(event.id)
                telemetry.balance(ledger.balance)
            }
            telemetry.command(command, decision.outcome)
            decision.outcome
        }
    }

    /** Rebuilds the state from journaled events, in order, without journaling or reporting them again. */
    @Synchronized
    fun recover(journal: Iterable<Event>) {
        for (event in journal) {
            val decision = ledger.decide(event, seen.contains(event.id))
            if (decision.outcome == Outcome.APPLIED) {
                ledger = decision.next
                seen.add(event.id)
            }
        }
        telemetry.balance(ledger.balance)
    }

    @Synchronized
    fun balance(): Long = ledger.balance

    companion object {
        const val DEFAULT_WINDOW: Int = 100_000
    }
}
