package service.shell

import service.core.Event
import service.orchestration.EventStore

/** In-memory journal: process lifetime only. Swap for a durable adapter behind the same port. */
final class MemoryStore extends EventStore:
  private var log = Vector.empty[Event]

  def append(event: Event): Unit = synchronized:
    log = log :+ event

  def events: Vector[Event] = synchronized(log)
