package service.orchestration

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Test
import service.core.Event
import service.core.Kind
import service.core.Outcome

class LedgerServiceTest {
    private class Spy : Telemetry {
        val calls = ArrayList<String>()

        override fun <T> span(
            name: String,
            body: () -> T,
        ): T {
            calls.add("span:$name")
            return body()
        }

        override fun command(
            command: String,
            outcome: Outcome,
        ) {
            calls.add("command:$command:$outcome")
        }

        override fun balance(minorUnits: Long) {
            calls.add("balance:$minorUnits")
        }
    }

    @Test
    fun anAppliedDepositIsJournaledCountedAndPublished() {
        val journal = ArrayList<Event>()
        val spy = Spy()
        val s = LedgerService({ journal.add(it) }, spy)
        assertEquals(Outcome.APPLIED, s.apply(Event("a", Kind.DEPOSIT, 7)))
        assertEquals(7, s.balance())
        assertEquals(1, journal.size)
        assertEquals(listOf("span:svc.deposit", "balance:7", "command:deposit:APPLIED"), spy.calls)
    }

    @Test
    fun aRejectedOrDuplicateCommandIsCountedButNeverJournaled() {
        val journal = ArrayList<Event>()
        val spy = Spy()
        val s = LedgerService({ journal.add(it) }, spy)
        assertEquals(Outcome.REJECTED, s.apply(Event("a", Kind.WITHDRAW, 1)))
        s.apply(Event("b", Kind.DEPOSIT, 2))
        assertEquals(Outcome.DUPLICATE, s.apply(Event("b", Kind.DEPOSIT, 2)))
        assertEquals(1, journal.size)
        assertEquals(2, s.balance())
        assertEquals("span:svc.withdraw", spy.calls[0])
        assertEquals("command:withdraw:REJECTED", spy.calls[1])
    }

    @Test
    fun aFailingJournalLeavesTheStateUnchanged() {
        val s = LedgerService({ throw IllegalStateException("disk") }, Spy())
        assertThrows(IllegalStateException::class.java) { s.apply(Event("a", Kind.DEPOSIT, 5)) }
        assertEquals(0, s.balance())
    }
}
