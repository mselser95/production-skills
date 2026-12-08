package service.core

/**
 * Units ledger: an immutable value holding only the balance. Deciding an event never mutates it and never
 * performs I/O, so the rules (conservation, no overdraft, idempotency) are testable without a process. The set of
 * ids already seen is NOT held here: a value that carried it would copy it on every applied event (quadratic in
 * the number of events) and could never forget an id. The caller owns that index, bounded, and passes the answer
 * in as `alreadySeen`.
 */
class Ledger private constructor(
    val balance: Long,
) {
    /** Decides one event against this ledger. A balance that would overflow is a rejection. */
    fun decide(
        event: Event,
        alreadySeen: Boolean,
    ): Decision {
        if (!event.valid()) {
            return Decision(Outcome.INVALID, this)
        }
        if (alreadySeen) {
            return Decision(Outcome.DUPLICATE, this)
        }
        val next: Long
        if (event.kind == Kind.DEPOSIT) {
            if (balance > Long.MAX_VALUE - event.amount) {
                return Decision(Outcome.REJECTED, this)
            }
            next = balance + event.amount
        } else {
            if (balance < event.amount) {
                return Decision(Outcome.REJECTED, this)
            }
            next = balance - event.amount
        }
        return Decision(Outcome.APPLIED, Ledger(next))
    }

    companion object {
        private val EMPTY = Ledger(0L)

        fun empty(): Ledger = EMPTY
    }
}
