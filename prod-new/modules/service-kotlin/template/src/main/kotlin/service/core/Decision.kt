package service.core

/** The outcome of deciding an event and the ledger that results (the same ledger unless APPLIED). */
data class Decision(
    val outcome: Outcome,
    val next: Ledger,
)
