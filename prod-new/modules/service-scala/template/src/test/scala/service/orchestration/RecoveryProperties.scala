package service.orchestration

import munit.ScalaCheckSuite
import org.scalacheck.{Gen, Prop}
import org.scalacheck.Prop.forAll
import scala.collection.mutable
import service.core.{Event, Kind, Outcome}

class RecoveryProperties extends ScalaCheckSuite:
  private final class Journal extends EventStore:
    private val log = mutable.ArrayBuffer.empty[Event]
    def append(event: Event): Unit =
      log += event
      ()
    def events: Vector[Event] = log.toVector

  private object Quiet extends Telemetry:
    def span[T](name: String)(body: => T): T = body
    def command(command: String, outcome: Outcome): Unit = ()
    def commandFailed(command: String): Unit = ()
    def balance(minorUnits: Long): Unit = ()

  private val event: Gen[Event] =
    for
      id <- Gen.choose(0, 6)
      kind <- Gen.oneOf(Kind.Deposit, Kind.Withdraw)
      amount <- Gen.choose(-1L, 9L)
    yield Event(s"e$id", kind, amount)

  private val history: Gen[(Int, List[Event])] =
    for
      window <- Gen.choose(1, 5)
      events <- Gen.choose(0, 60).flatMap(n => Gen.listOfN(n, event))
    yield (window, events)

  /** Applies a random history live; the journal then holds exactly the admitted events, in order. */
  private def live(window: Int, events: List[Event]): (LedgerService, Journal) =
    val journal = Journal()
    val service = LedgerService(journal, Quiet, window)
    assert(service.recover(Vector.empty).isRight)
    events.foreach(service.apply)
    (service, journal)

  property("the window rebuilt with the same size equals the live window, members and order"):
    forAll(history): (window, events) =>
      val (writer, journal) = live(window, events)
      val restarted = LedgerService(Journal(), Quiet, window)
      Prop(
        restarted
          .recover(journal.events)
          .isRight && restarted.windowMembers == writer.windowMembers && restarted.balance == writer.balance
      )

  property("a larger window at recovery rebuilds the same balance: replay does not consult the window"):
    forAll(history): (window, events) =>
      val (writer, journal) = live(window, events)
      val restarted = LedgerService(Journal(), Quiet, window + 3)
      Prop(restarted.recover(journal.events).isRight && restarted.balance == writer.balance)
