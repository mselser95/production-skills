package service.shell

import service.core.Event
import service.orchestration.EventStore
import java.util.Collections

/** In-memory journal: process lifetime only. Swap for a durable adapter behind the same port. */
class MemoryStore : EventStore {
    private val log: MutableList<Event> = Collections.synchronizedList(ArrayList())

    override fun append(event: Event) {
        log.add(event)
    }

    fun size(): Int = log.size

    /** A snapshot of the journal, oldest first: what a restarted service recovers from. */
    fun entries(): List<Event> = synchronized(log) { ArrayList(log) }
}
