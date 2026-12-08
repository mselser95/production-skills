package service.core

/**
 * Units ledger: an immutable value. Deciding an event never mutates it and never performs I/O, so
 * the rules (conservation, no overdraft, idempotency) are testable without a process.
 */
class Ledger private constructor(
    val balance: Long,
    private val seen: Set<String>,
) {
    fun has(id: String): Boolean = seen.contains(id)

    /** Decides one event against this ledger. A balance that would overflow is a rejection. */
    fun decide(event: Event): Decision {
        if (!event.valid()) {
            return Decision(Outcome.INVALID, this)
        }
        if (seen.contains(event.id)) {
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
        return Decision(Outcome.APPLIED, Ledger(next, seen + event.id))
    }

    companion object {
        private val EMPTY = Ledger(0L, emptySet())

        fun empty(): Ledger = EMPTY
    }
}
