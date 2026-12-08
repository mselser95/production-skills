package service.orchestration

/**
 * The idempotency index: the ids of the most recent [capacity] applied events. Insertion is O(1); when the window is
 * full the oldest id is forgotten, so a retry older than the window is treated as a new event. Size the window above
 * your clients' maximum retry horizon (events per retry horizon, not seconds). Not thread-safe: the single writer
 * (LedgerService) calls it under its own lock.
 */
class SeenWindow(
    private val capacity: Int,
) {
    private val order = ArrayDeque<String>()
    private val ids = HashSet<String>()

    init {
        require(capacity >= 1) { "the idempotency window must hold at least one id" }
    }

    fun contains(id: String): Boolean = ids.contains(id)

    fun add(id: String) {
        if (!ids.add(id)) {
            return
        }
        order.addLast(id)
        if (order.size > capacity) {
            ids.remove(order.removeFirst())
        }
    }

    fun size(): Int = ids.size
}
