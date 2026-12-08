package service.core

class LedgerSuite extends munit.FunSuite:
  private def dep(id: String, n: Long) = Event(id, Kind.Deposit, n)
  private def wd(id: String, n: Long) = Event(id, Kind.Withdraw, n)

  private def next(l: Ledger, e: Event, seen: Boolean = false): Ledger =
    l.decide(e, seen).fold(error => fail(s"unexpected refusal $error"), identity)

  test("a deposit then a withdrawal moves the balance"):
    val l = next(next(Ledger.empty, dep("a", 10)), wd("b", 4))
    assertEquals(l.balance, 6L)

  test("an uncovered withdrawal is refused and leaves the ledger alone"):
    val l = next(Ledger.empty, dep("a", 5))
    assertEquals(l.decide(wd("b", 6), false).left.toOption, Some(DomainError.InsufficientFunds))
    assertEquals(next(l, wd("c", 5)).balance, 0L)

  test("a repeated id is a duplicate and changes nothing"):
    val l = next(Ledger.empty, dep("a", 5))
    assertEquals(l.decide(dep("a", 5), true).left.toOption, Some(DomainError.AlreadySeen))
    assertEquals(DomainError.AlreadySeen.outcome, Outcome.Duplicate)

  test("an event needs a bounded non-empty id and a positive amount"):
    def refusal(e: Event) = Ledger.empty.decide(e, false).left.toOption
    assertEquals(refusal(dep("", 1)), Some(DomainError.InvalidEvent))
    assertEquals(refusal(dep("a", 0)), Some(DomainError.InvalidEvent))
    assertEquals(refusal(dep("a", -1)), Some(DomainError.InvalidEvent))
    assertEquals(refusal(dep("a", 1)), None)
    val max = "x" * Event.MaxIdLength
    assertEquals(refusal(dep(max, 1)), None)
    assertEquals(refusal(dep(max + "x", 1)), Some(DomainError.InvalidEvent))

  test("a deposit that would overflow is refused"):
    val l = next(Ledger.empty, dep("a", Long.MaxValue))
    assertEquals(l.decide(dep("b", 1), false).left.toOption, Some(DomainError.BalanceOverflow))
    assertEquals(l.balance, Long.MaxValue)
    val almost = next(Ledger.empty, dep("a", Long.MaxValue - 1))
    assertEquals(almost.decide(dep("b", 1), false).isRight, true)

  test("every refusal maps to the outcome the metrics and the HTTP status use"):
    assertEquals(DomainError.InvalidEvent.outcome, Outcome.Invalid)
    assertEquals(DomainError.InsufficientFunds.outcome, Outcome.Rejected)
    assertEquals(DomainError.BalanceOverflow.outcome, Outcome.Rejected)
