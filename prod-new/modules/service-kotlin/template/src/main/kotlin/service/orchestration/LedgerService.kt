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

    private enum class Recovery { NONE, DONE, FAILED }

    @Volatile private var recovery = Recovery.NONE

    /** Applies one event; the whole command runs in one span named svc.deposit or svc.withdraw. */
    @Synchronized
    fun apply(event: Event): Outcome {
        requireServing()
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

    /**
     * Rebuilds the state from the journaled events, oldest first, on a FRESH service, without journaling or reporting
     * them again. The journal is the truth: only events the core admitted were ever journaled, so every entry is
     * replayed as applied and none is judged against the idempotency window (an id may legitimately be in the journal
     * twice: it left the live window between its two applications). An id's window position is that of its LAST
     * occurrence, as it was live. An entry the core refuses (an invalid event, or one the balance could not take) means
     * the journal is corrupt: this throws [IllegalStateException] naming the entry's index and id (never an amount),
     * publishes nothing, and the service then refuses [apply] and [balance] rather than serve a ledger rebuilt from
     * part of the journal. Called a second time, or after a command was applied, it fails fast and changes nothing.
     */
    @Synchronized
    fun recover(journal: Iterable<Event>) {
        check(
            recovery == Recovery.NONE && seen.size() == 0,
        ) { "recover must be the first and only call on a fresh service" }
        var index = 0
        for (event in journal) {
            val decision = ledger.decide(event, false)
            if (decision.outcome != Outcome.APPLIED) {
                recovery = Recovery.FAILED
                throw IllegalStateException(
                    "corrupt journal: entry $index (id=${event.id.take(
                        Event.MAX_ID_LENGTH,
                    )}) replays as ${decision.outcome}",
                )
            }
            ledger = decision.next
            seen.moveToBack(event.id)
            index++
        }
        recovery = Recovery.DONE
        telemetry.balance(ledger.balance)
    }

    /** True once [recover] has succeeded: the readiness signal (read without the lock, so a slow append never stalls a probe). */
    fun recovered(): Boolean = recovery == Recovery.DONE

    private fun requireServing() {
        check(recovery != Recovery.FAILED) { "recovery from the journal failed: the service must not serve" }
    }

    @Synchronized
    fun balance(): Long {
        requireServing()
        return ledger.balance
    }

    companion object {
        const val DEFAULT_WINDOW: Int = 100_000
    }
}
