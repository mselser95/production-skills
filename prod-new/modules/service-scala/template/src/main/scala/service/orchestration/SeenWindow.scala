package service.orchestration

import scala.collection.mutable

/** The idempotency index: the ids of the most recent `capacity` applied events, oldest first. Insertion is O(1); when
  * the window is full the oldest id is forgotten, so a retry older than the window is treated as a new event. Adding an
  * id that is already a member moves it to the back (the position of its LAST application), which live traffic never
  * does (a member is a duplicate and is not applied) but a replayed journal can: one id may legitimately appear twice
  * in it. Size the window above your clients' maximum retry horizon (events per retry horizon, not seconds). Not
  * thread-safe: the single writer (LedgerService) calls it under its own lock.
  */
final class SeenWindow(capacity: Int):
  require(capacity >= 1, "the idempotency window must hold at least one id")

  private val ids = mutable.LinkedHashSet.empty[String]

  def contains(id: String): Boolean = ids.contains(id)

  def add(id: String): Unit =
    val _ = ids.remove(id)
    val _ = ids.add(id)
    if ids.size > capacity then
      val _ = ids.remove(ids.head)

  def size: Int = ids.size

  /** The members, oldest first. */
  def members: Vector[String] = ids.toVector
