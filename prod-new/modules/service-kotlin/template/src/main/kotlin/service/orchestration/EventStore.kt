package service.orchestration

import service.core.Event

/** Port: the journal. An append that returns normally is durable as far as this port promises. */
fun interface EventStore {
    fun append(event: Event)
}
