package service.orchestration

import scala.collection.mutable
import service.core.{DomainError, Event, Kind, Outcome}

class LedgerServiceSuite extends munit.FunSuite:
  /** A journal that lives as long as the test: a "restart" is a new writer over the same journal. */
  private final class Journal(failing: Boolean = false) extends EventStore:
    private val log = mutable.ArrayBuffer.empty[Event]
    def append(event: Event): Unit =
      if failing then throw IllegalStateException("disk")
      log += event
      ()
    def events: Vector[Event] = log.toVector

  private final class Spy(failOn: Set[String] = Set.empty) extends Telemetry:
    val calls = mutable.ArrayBuffer.empty[String]
    private def note(call: String): Unit =
      calls += call
      if failOn.contains(call.takeWhile(_ != ':')) then throw IllegalArgumentException("telemetry")
    def span[T](name: String)(body: => T): T =
      calls += s"span:$name"
      body
    def command(command: String, outcome: Outcome): Unit = note(s"command:$command:$outcome")
    def commandFailed(command: String): Unit = note(s"failed:$command")
    def balance(minorUnits: Long): Unit = note(s"balance:$minorUnits")

  private def ev(id: String, n: Long, kind: Kind = Kind.Deposit) = Event(id, kind, n)

  /** A service that has recovered its (possibly empty) journal; the recovery's own report is cleared from the spy. */
  private def started(journal: Journal, spy: Spy, window: Int = LedgerService.DefaultWindow): LedgerService =
    val s = LedgerService(journal, spy, window)
    assertEquals(s.recover(journal.events), Right(()))
    spy.calls.clear()
    s

  test("an applied deposit is journaled, counted and published"):
    val journal = Journal()
    val spy = Spy()
    val s = started(journal, spy)
    assertEquals(s.apply(ev("a", 7)), Outcome.Applied)
    assertEquals(s.balance, 7L)
    assertEquals(journal.events.size, 1)
    assertEquals(spy.calls.toList, List("span:svc.deposit", "balance:7", "command:deposit:Applied"))

  test("a rejected or duplicate command is counted but never journaled"):
    val journal = Journal()
    val spy = Spy()
    val s = started(journal, spy)
    assertEquals(s.apply(ev("a", 1, Kind.Withdraw)), Outcome.Rejected)
    s.apply(ev("b", 2))
    assertEquals(s.apply(ev("b", 2)), Outcome.Duplicate)
    assertEquals(journal.events.size, 1)
    assertEquals(s.balance, 2L)
    assertEquals(spy.calls(0), "span:svc.withdraw")
    assertEquals(spy.calls(1), "command:withdraw:Rejected")

  test("a failing journal leaves the state unchanged"):
    val spy = Spy()
    val s = started(Journal(failing = true), spy)
    intercept[IllegalStateException](s.apply(ev("a", 5)))
    assertEquals(s.balance, 0L)
    // the failure is counted (and no balance is published), and the id was not remembered: a retry is a new event
    assertEquals(spy.calls.toList, List("span:svc.deposit", "failed:deposit"))
    intercept[IllegalStateException](s.apply(ev("a", 5)))
    assertEquals(spy.calls.toList, List("span:svc.deposit", "failed:deposit", "span:svc.deposit", "failed:deposit"))

  test("a failing counter does not hide the journal failure"):
    val s = started(Journal(failing = true), Spy(failOn = Set("failed")))
    val thrown = intercept[IllegalStateException](s.apply(ev("a", 5)))
    // the caller sees the journal's exception, with the telemetry one attached; the state is unchanged
    assertEquals(thrown.getMessage, "disk")
    assertEquals(thrown.getSuppressed.toList.map(_.getMessage), List("telemetry"))
    assertEquals(s.balance, 0L)

  test("a duplicate inside the window is not applied and one outside is applied again"):
    val journal = Journal()
    val s = started(journal, Spy(), 2)
    s.apply(ev("a", 1))
    s.apply(ev("b", 1))
    assertEquals(s.apply(ev("a", 1)), Outcome.Duplicate)
    assertEquals(s.balance, 2L)
    s.apply(ev("c", 1))
    // "a" was the oldest of two: the window forgot it, so a retry that late is a NEW event (documented in the README)
    assertEquals(s.apply(ev("a", 1)), Outcome.Applied)
    assertEquals(s.balance, 4L)
    assertEquals(journal.events.size, 4)

  test("recovering from the journal rebuilds balance and window and publishes the balance once"):
    val old = Journal()
    val first = started(old, Spy(), 10)
    first.apply(ev("a", 5))
    first.apply(ev("b", 2, Kind.Withdraw))
    // the writer crashes: a new one starts over the same journal
    val spy = Spy()
    val restarted = LedgerService(old, spy, 10)
    assertEquals(restarted.recover(old.events), Right(()))
    assertEquals(restarted.balance, 3L)
    assertEquals(old.events.size, 2)
    assertEquals(spy.calls.toList, List("balance:3"))
    assertEquals(restarted.apply(ev("a", 5)), Outcome.Duplicate)
    assertEquals(restarted.balance, 3L)

  test("a restarted writer continues with the same balance as the one that crashed"):
    val journal = Journal()
    val first = started(journal, Spy())
    List(ev("a", 10), ev("b", 3, Kind.Withdraw), ev("c", 1)).foreach(first.apply)
    val restarted = started(journal, Spy())
    assertEquals(restarted.balance, first.balance)
    assertEquals(restarted.apply(ev("d", 4)), Outcome.Applied)
    assertEquals(restarted.balance, 12L)

  test("a failing reporter does not wipe or change the state"):
    val journal = Journal()
    val s = started(journal, Spy(failOn = Set("command", "balance")))
    intercept[IllegalArgumentException](s.apply(ev("a", 5)))
    // the journal accepted the event before the reporter failed: the state is what the journal says, nothing was lost
    assertEquals(s.balance, 5L)
    assertEquals(journal.events.size, 1)
    // the retry of the very same command is a duplicate, not a second deposit
    val again = started(journal, Spy())
    assertEquals(again.apply(ev("a", 5)), Outcome.Duplicate)
    assertEquals(journal.events.size, 1)

  test(
    "a refused journal entry fails the recovery, naming its index and id, and the service refuses commands"
  ):
    val journal = Journal()
    val spy = Spy()
    val s = LedgerService(journal, spy, 10)
    val failed = s.recover(Vector(ev("a", 5), ev("b", 9, Kind.Withdraw)))
    assertEquals(failed, Left(RecoveryError.Refused(1, "b", DomainError.InsufficientFunds)))
    val message = failed.left.toOption.get.message
    assert(message.contains("1") && message.contains("b"), message)
    assert(!message.contains("9") && !message.contains("5"), "the message must not carry an amount: " + message)
    // nothing was published, nothing journaled, and the state is not served
    assertEquals(spy.calls.toList, Nil)
    assertEquals(journal.events.size, 0)
    assert(!s.recovered)
    intercept[IllegalStateException](s.apply(ev("c", 1)))
    intercept[IllegalStateException](s.balance)
    // a failed recovery is final: it cannot be retried onto the same instance
    assertEquals(s.recover(Vector(ev("a", 5))), Left(RecoveryError.NotFresh))
    assert(!s.recovered)

  test("an invalid journal entry fails the recovery too, at its own index"):
    val s = LedgerService(Journal(), Spy(), 10)
    assertEquals(s.recover(Vector(ev("a", 5), ev("", 1))), Left(RecoveryError.Refused(1, "", DomainError.InvalidEvent)))
    assert(!s.recovered)
    assertEquals(
      LedgerService(Journal(), Spy(), 10).recover(Vector(ev("z", 0))),
      Left(RecoveryError.Refused(0, "z", DomainError.InvalidEvent))
    )

  test("replay applies every journal entry whatever the window says"):
    // the journal legitimately holds "a" twice: it left a window of one between its two applications
    val journal = Vector(ev("a", 1), ev("b", 1), ev("a", 1))
    val wide = LedgerService(Journal(), Spy(), 3)
    assertEquals(wide.recover(journal), Right(()))
    assertEquals(wide.balance, 3L)
    val narrow = LedgerService(Journal(), Spy(), 1)
    assertEquals(narrow.recover(journal), Right(()))
    assertEquals(narrow.balance, 3L)

  test("an id that occurs twice in the journal sits in the rebuilt window at its last occurrence"):
    val live = Journal()
    val writer = started(live, Spy(), 1)
    List(ev("a", 1), ev("b", 1), ev("a", 1)).foreach(e => assertEquals(writer.apply(e), Outcome.Applied))
    assertEquals(live.events.map(_.id), Vector("a", "b", "a"))
    val restarted = LedgerService(live, Spy(), 3)
    assertEquals(restarted.recover(live.events), Right(()))
    assertEquals(restarted.windowMembers, Vector("b", "a"))
    assertEquals(restarted.apply(ev("c", 1)), Outcome.Applied)
    assertEquals(restarted.apply(ev("d", 1)), Outcome.Applied)
    // the window now holds a, c, d: "b" was evicted first, "a" is still remembered
    assertEquals(restarted.apply(ev("a", 1)), Outcome.Duplicate)
    assertEquals(restarted.apply(ev("b", 1)), Outcome.Applied)

  test("recover runs once and a second call or one after a command does not fold onto the state"):
    val journal = Journal()
    val s = LedgerService(journal, Spy(), 10)
    assertEquals(s.recover(Vector(ev("a", 5))), Right(()))
    assertEquals(s.recover(Vector(ev("a", 5))), Left(RecoveryError.NotFresh))
    assertEquals(s.balance, 5L)
    assertEquals(s.apply(ev("b", 2)), Outcome.Applied)
    assertEquals(s.recover(journal.events), Left(RecoveryError.NotFresh))
    assertEquals(s.balance, 7L)

  test("a service that has not recovered refuses commands and the balance"):
    val s = LedgerService(Journal(), Spy())
    assert(!s.recovered)
    intercept[IllegalStateException](s.apply(ev("a", 1)))
    intercept[IllegalStateException](s.balance)
