package service.core

/** The two commands the ledger knows. */
enum class Kind {
    DEPOSIT,
    WITHDRAW,
}

/** One ledger command with a caller-chosen id: the id makes a re-delivery harmless. */
data class Event(
    val id: String,
    val kind: Kind,
    val amount: Long,
) {
    /** An event is admissible when its id is bounded and non-empty and its amount is positive. */
    fun valid(): Boolean = id.isNotEmpty() && id.length <= MAX_ID_LENGTH && amount > 0

    companion object {
        const val MAX_ID_LENGTH: Int = 64
    }
}
