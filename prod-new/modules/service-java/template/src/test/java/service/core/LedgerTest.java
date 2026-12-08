package service.core;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertTrue;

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
    Ledger l = Ledger.empty().decide(dep("a", 10)).next().decide(wd("b", 4)).next();
    assertEquals(6, l.balance());
    assertTrue(l.has("a"));
    assertTrue(l.has("b"));
    assertFalse(l.has("c"));
  }

  @Test
  void anUncoveredWithdrawalIsRejectedAndLeavesTheLedgerAlone() {
    Ledger l = Ledger.empty().decide(dep("a", 5)).next();
    Decision d = l.decide(wd("b", 6));
    assertEquals(Outcome.REJECTED, d.outcome());
    assertSame(l, d.next());
    assertEquals(Outcome.APPLIED, l.decide(wd("c", 5)).outcome());
    assertEquals(0, l.decide(wd("c", 5)).next().balance());
  }

  @Test
  void aRepeatedIdIsADuplicateAndChangesNothing() {
    Ledger l = Ledger.empty().decide(dep("a", 5)).next();
    Decision d = l.decide(dep("a", 5));
    assertEquals(Outcome.DUPLICATE, d.outcome());
    assertSame(l, d.next());
  }

  @Test
  void anEventNeedsABoundedNonEmptyIdAndAPositiveAmount() {
    assertEquals(Outcome.INVALID, Ledger.empty().decide(dep("", 1)).outcome());
    assertEquals(Outcome.INVALID, Ledger.empty().decide(dep("a", 0)).outcome());
    assertEquals(Outcome.INVALID, Ledger.empty().decide(dep("a", -1)).outcome());
    assertEquals(Outcome.APPLIED, Ledger.empty().decide(dep("a", 1)).outcome());
    String max = "x".repeat(Event.MAX_ID_LENGTH);
    assertEquals(Outcome.APPLIED, Ledger.empty().decide(dep(max, 1)).outcome());
    assertEquals(Outcome.INVALID, Ledger.empty().decide(dep(max + "x", 1)).outcome());
  }

  @Test
  void aDepositThatWouldOverflowIsRejected() {
    Ledger l = Ledger.empty().decide(dep("a", Long.MAX_VALUE)).next();
    assertEquals(Outcome.REJECTED, l.decide(dep("b", 1)).outcome());
    assertEquals(Long.MAX_VALUE, l.balance());
    Ledger almost = Ledger.empty().decide(dep("a", Long.MAX_VALUE - 1)).next();
    assertEquals(Outcome.APPLIED, almost.decide(dep("b", 1)).outcome());
  }
}
