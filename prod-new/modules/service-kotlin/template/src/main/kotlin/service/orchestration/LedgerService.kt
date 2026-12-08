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

    private enum class Recovery { NONE, RUNNING, DONE, FAILED }

    // NONE -> RUNNING -> DONE or FAILED, once: DONE and FAILED are terminal, nothing ever leaves them (only a failure INSIDE the fold sets FAILED)
    @Volatile private var recovery = Recovery.NONE

    /**
     * Applies one event; the whole command runs in one span named svc.deposit or svc.withdraw. Refused with
     * [NotServingException] unless [recover] has SUCCEEDED (fail closed: an empty ledger and an empty window are not a
     * state to serve from). The refusal is decided before taking the lock, so a command sent while recovery is running
     * is answered at once instead of waiting behind it.
     */
    fun apply(event: Event): Outcome {
        requireServing()
        return applyLocked(event)
    }

    @Synchronized
    private fun applyLocked(event: Event): Outcome {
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
     * part of the journal. A failure INSIDE the fold (a corrupt entry, a failing journal iterator or counter) leaves the
     * service NOT serving, and a failed recovery is final. A second call throws before touching anything: a recovered
     * service stays recovered, a failed one stays failed.
     */
    @Synchronized
    fun recover(journal: Iterable<Event>) {
        // the precondition is thrown BEFORE any state change: a second call leaves the service exactly as it was (DONE stays DONE, FAILED stays FAILED)
        check(recovery == Recovery.NONE) { "recover runs once, on a fresh service, before the first command" }
        recovery = Recovery.RUNNING
        var succeeded = false
        try {
            var index = 0
            for (event in journal) {
                val decision = ledger.decide(event, false)
                check(decision.outcome == Outcome.APPLIED) {
                    "corrupt journal: entry $index (id=${event.id.take(
                        Event.MAX_ID_LENGTH,
                    )}) replays as ${decision.outcome}"
                }
                ledger = decision.next
                seen.moveToBack(event.id)
                index++
            }
            telemetry.balance(ledger.balance)
            succeeded = true
            recovery = Recovery.DONE
        } finally {
            if (!succeeded) {
                recovery = Recovery.FAILED
            }
        }
    }

    /** True once [recover] has succeeded: the readiness signal (read without the lock, so a slow append never stalls a probe). */
    fun recovered(): Boolean = recovery == Recovery.DONE

    /** True after a recovery that threw: final, the readiness endpoint says so. */
    fun recoveryFailed(): Boolean = recovery == Recovery.FAILED

    private fun requireServing() {
        if (recovery != Recovery.DONE) {
            throw NotServingException(
                if (recovery ==
                    Recovery.FAILED
                ) {
                    "recovery from the journal failed"
                } else {
                    "recovery has not completed"
                },
            )
        }
    }

    /** The balance; refused with [NotServingException] unless [recover] has succeeded. */
    fun balance(): Long {
        requireServing()
        return balanceLocked()
    }

    @Synchronized
    private fun balanceLocked(): Long {
        requireServing()
        return ledger.balance
    }

    /** The window's ids, oldest first (tests). */
    @Synchronized
    internal fun seenIds(): List<String> = seen.ids()

    companion object {
        const val DEFAULT_WINDOW: Int = 100_000
    }
}

/** The service is not serving: recovery has not completed or has failed. A transport maps it to 503, never to a server error. */
class NotServingException(
    message: String,
) : IllegalStateException(message)
