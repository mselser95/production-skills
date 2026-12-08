package service.orchestration

import service.core.Event

/** Port: the journal. An append that returns normally is durable as far as this port promises; `events` returns
  * everything appended so far, in order, and is what a restarted writer rebuilds its state from.
  */
trait EventStore:
  def append(event: Event): Unit
  def events: Vector[Event]
