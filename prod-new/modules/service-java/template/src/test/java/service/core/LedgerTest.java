package service.core;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertThrows;

import org.junit.jupiter.api.Test;
import service.core.Event.Kind;

class LedgerTest {
  private static Event dep(String id, long n) {
    return new Event(id, Kind.DEPOSIT, n);
  }

  private static Event wd(String id, long n) {
    return new Event(id, Kind.WITHDRAW, n);
  }

  @Test
  void depositThenWithdrawMovesTheBalance() {
    Ledger l = Ledger.empty().decide(dep("a", 10), false).next().decide(wd("b", 4), false).next();
    assertEquals(6, l.balance());
  }

  @Test
  void anUncoveredWithdrawalIsRejectedAndLeavesTheLedgerAlone() {
    Ledger l = Ledger.empty().decide(dep("a", 5), false).next();
    Decision d = l.decide(wd("b", 6), false);
    assertEquals(Outcome.REJECTED, d.outcome());
    assertSame(l, d.next());
    assertEquals(Outcome.APPLIED, l.decide(wd("c", 5), false).outcome());
    assertEquals(0, l.decide(wd("c", 5), false).next().balance());
  }

  @Test
  void aRepeatedIdIsADuplicateAndChangesNothing() {
    Ledger l = Ledger.empty().decide(dep("a", 5), false).next();
    Decision d = l.decide(dep("a", 5), true);
    assertEquals(Outcome.DUPLICATE, d.outcome());
    assertSame(l, d.next());
  }

  @Test
  void anEventNeedsABoundedNonEmptyIdAndAPositiveAmount() {
    assertEquals(Outcome.INVALID, Ledger.empty().decide(dep("", 1), false).outcome());
    assertEquals(Outcome.INVALID, Ledger.empty().decide(dep("a", 0), false).outcome());
    assertEquals(Outcome.INVALID, Ledger.empty().decide(dep("a", -1), false).outcome());
    assertEquals(Outcome.APPLIED, Ledger.empty().decide(dep("a", 1), false).outcome());
    String max = "x".repeat(Event.MAX_ID_LENGTH);
    assertEquals(Outcome.APPLIED, Ledger.empty().decide(dep(max, 1), false).outcome());
    assertEquals(Outcome.INVALID, Ledger.empty().decide(dep(max + "x", 1), false).outcome());
  }

  @Test
  void aDepositThatWouldOverflowIsRejected() {
    Ledger l = Ledger.empty().decide(dep("a", Long.MAX_VALUE), false).next();
    assertEquals(Outcome.REJECTED, l.decide(dep("b", 1), false).outcome());
    assertEquals(Long.MAX_VALUE, l.balance());
    Ledger almost = Ledger.empty().decide(dep("a", Long.MAX_VALUE - 1), false).next();
    assertEquals(Outcome.APPLIED, almost.decide(dep("b", 1), false).outcome());
  }

  @Test
  void theLedgerValueRemembersNoIds() {
    // two ledgers reached through different ids are the SAME value: the only state is the balance,
    // so a ledger costs O(1) however many events it absorbed (the seen-id index lives outside core)
    Ledger viaA = Ledger.empty().decide(dep("a", 5), false).next();
    Ledger viaB = Ledger.empty().decide(dep("b", 5), false).next();
    assertEquals(viaA, viaB);
    assertEquals("Ledger[balance=5]", viaA.toString());
    Ledger many = Ledger.empty();
    for (int i = 0; i < 1000; i++) {
      many = many.decide(dep("id" + i, 1), false).next();
    }
    assertEquals(new Ledger(1000), many);
  }

  @Test
  void aSeenIdIsADuplicateOnlyWhenTheCallerSaysSo() {
    Event e = dep("a", 5);
    assertEquals(Outcome.APPLIED, Ledger.empty().decide(e, false).outcome());
    assertEquals(Outcome.DUPLICATE, Ledger.empty().decide(e, true).outcome());
    assertEquals(Outcome.INVALID, Ledger.empty().decide(dep("", 5), true).outcome());
  }

  @Test
  void aNegativeBalanceCannotBeBuilt() {
    assertThrows(IllegalArgumentException.class, () -> new Ledger(-1));
  }
}
