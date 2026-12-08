package service.core

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertSame
import org.junit.jupiter.api.Test

class LedgerTest {
    private fun dep(
        id: String,
        n: Long,
    ) = Event(id, Kind.DEPOSIT, n)

    private fun wd(
        id: String,
        n: Long,
    ) = Event(id, Kind.WITHDRAW, n)

    @Test
    fun depositThenWithdrawMovesTheBalance() {
        val l =
            Ledger
                .empty()
                .decide(dep("a", 10), false)
                .next
                .decide(wd("b", 4), false)
                .next
        assertEquals(6, l.balance)
    }

    @Test
    fun anUncoveredWithdrawalIsRejectedAndLeavesTheLedgerAlone() {
        val l = Ledger.empty().decide(dep("a", 5), false).next
        val d = l.decide(wd("b", 6), false)
        assertEquals(Outcome.REJECTED, d.outcome)
        assertSame(l, d.next)
        assertEquals(Outcome.APPLIED, l.decide(wd("c", 5), false).outcome)
        assertEquals(0, l.decide(wd("c", 5), false).next.balance)
    }

    @Test
    fun aRepeatedIdIsADuplicateAndChangesNothing() {
        val l = Ledger.empty().decide(dep("a", 5), false).next
        val d = l.decide(dep("a", 5), true)
        assertEquals(Outcome.DUPLICATE, d.outcome)
        assertSame(l, d.next)
    }

    @Test
    fun anEventNeedsABoundedNonEmptyIdAndAPositiveAmount() {
        assertEquals(Outcome.INVALID, Ledger.empty().decide(dep("", 1), false).outcome)
        assertEquals(Outcome.INVALID, Ledger.empty().decide(dep("a", 0), false).outcome)
        assertEquals(Outcome.INVALID, Ledger.empty().decide(dep("a", -1), false).outcome)
        assertEquals(Outcome.APPLIED, Ledger.empty().decide(dep("a", 1), false).outcome)
        val max = "x".repeat(Event.MAX_ID_LENGTH)
        assertEquals(Outcome.APPLIED, Ledger.empty().decide(dep(max, 1), false).outcome)
        assertEquals(Outcome.INVALID, Ledger.empty().decide(dep(max + "x", 1), false).outcome)
    }

    @Test
    fun aDepositThatWouldOverflowIsRejected() {
        val l = Ledger.empty().decide(dep("a", Long.MAX_VALUE), false).next
        assertEquals(Outcome.REJECTED, l.decide(dep("b", 1), false).outcome)
        assertEquals(Long.MAX_VALUE, l.balance)
        val almost = Ledger.empty().decide(dep("a", Long.MAX_VALUE - 1), false).next
        assertEquals(Outcome.APPLIED, almost.decide(dep("b", 1), false).outcome)
    }
}
