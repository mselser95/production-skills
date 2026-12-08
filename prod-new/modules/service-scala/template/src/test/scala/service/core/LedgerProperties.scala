package service.core

import munit.ScalaCheckSuite
import org.scalacheck.{Gen, Prop}
import org.scalacheck.Prop.forAll

class LedgerProperties extends ScalaCheckSuite:
  private val event: Gen[Event] =
    for
      id <- Gen.choose(0, 6)
      kind <- Gen.oneOf(Kind.Deposit, Kind.Withdraw)
      amount <- Gen.choose(-2L, 50L)
    yield Event(s"e$id", kind, amount)

  private val events: Gen[List[Event]] = Gen.listOfN(40, event).flatMap(l => Gen.choose(0, 40).map(l.take))

  /** The caller's side of the contract: the ids of the applied events, unbounded here because the lists are short. */
  private def run(log: List[Event]): (Ledger, Long, List[Event]) =
    log
      .foldLeft((Ledger.empty, 0L, List.empty[Event]), Set.empty[String]) {
        case (((ledger, expected, applied), seen), e) =>
          ledger.decide(e, seen.contains(e.id)) match
            case Right(next) =>
              val delta = if e.kind == Kind.Deposit then e.amount else -e.amount
              ((next, expected + delta, applied :+ e), seen + e.id)
            case Left(_) => ((ledger, expected, applied), seen)
      }
      ._1

  property("any sequence conserves the balance and never goes negative"):
    forAll(events): log =>
      val (ledger, expected, _) = run(log)
      Prop(ledger.balance >= 0L && ledger.balance == expected)

  property("re-applying an admitted event changes nothing"):
    forAll(events): log =>
      val (ledger, _, applied) = run(log)
      val seen = applied.map(_.id).toSet
      Prop(applied.forall(e => ledger.decide(e, seen.contains(e.id)).left.toOption.contains(DomainError.AlreadySeen)))

  property("replaying the applied log rebuilds the state"):
    forAll(events): log =>
      val (live, _, applied) = run(log)
      val (replayed, _, again) = run(applied)
      Prop(live.balance == replayed.balance && again == applied)
