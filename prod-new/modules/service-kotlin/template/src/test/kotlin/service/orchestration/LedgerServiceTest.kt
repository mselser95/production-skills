package service.orchestration

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Test
import service.core.Event
import service.core.Kind
import service.core.Outcome

class LedgerServiceTest {
    private class Spy(
        private val failingCounter: Boolean = false,
    ) : Telemetry {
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

        override fun commandFailed(command: String) {
            calls.add("failed:$command")
            if (failingCounter) throw IllegalArgumentException("telemetry")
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
        val spy = Spy()
        val s = LedgerService({ throw IllegalStateException("disk") }, spy)
        assertThrows(IllegalStateException::class.java) { s.apply(Event("a", Kind.DEPOSIT, 5)) }
        assertEquals(0, s.balance())
        // the failure is counted (and no balance is published), and the id was not remembered: a retry is a new event
        assertEquals(listOf("span:svc.deposit", "failed:deposit"), spy.calls)
        assertThrows(IllegalStateException::class.java) { s.apply(Event("a", Kind.DEPOSIT, 5)) }
        assertEquals(listOf("span:svc.deposit", "failed:deposit", "span:svc.deposit", "failed:deposit"), spy.calls)
    }

    @Test
    fun aFailingCounterDoesNotHideTheJournalFailure() {
        val spy = Spy(failingCounter = true)
        val s = LedgerService({ throw IllegalStateException("disk") }, spy)
        val thrown = assertThrows(IllegalStateException::class.java) { s.apply(Event("a", Kind.DEPOSIT, 5)) }
        // the caller sees the journal's exception, with the telemetry one attached; the state is unchanged
        assertEquals("disk", thrown.message)
        assertEquals(listOf("telemetry"), thrown.suppressed.map { it.message })
        assertEquals(0, s.balance())
        assertEquals(listOf("span:svc.deposit", "failed:deposit"), spy.calls)
    }

    @Test
    fun aDuplicateInsideTheWindowIsNotAppliedAndOneOutsideIsAppliedAgain() {
        val journal = ArrayList<Event>()
        val s = LedgerService({ journal.add(it) }, Spy(), 2)
        s.apply(Event("a", Kind.DEPOSIT, 1))
        s.apply(Event("b", Kind.DEPOSIT, 1))
        assertEquals(Outcome.DUPLICATE, s.apply(Event("a", Kind.DEPOSIT, 1)))
        assertEquals(2, s.balance())
        s.apply(Event("c", Kind.DEPOSIT, 1))
        // "a" was the oldest of two: the window forgot it, so a retry that late is a NEW event (documented in the README)
        assertEquals(Outcome.APPLIED, s.apply(Event("a", Kind.DEPOSIT, 1)))
        assertEquals(4, s.balance())
        assertEquals(4, journal.size)
    }

    @Test
    fun recoveringFromTheJournalRebuildsBalanceAndWindowWithoutJournalingAgain() {
        val journal = ArrayList<Event>()
        journal.add(Event("a", Kind.DEPOSIT, 5))
        journal.add(Event("b", Kind.WITHDRAW, 2))
        val fresh = ArrayList<Event>()
        val s = LedgerService({ fresh.add(it) }, Spy(), 10)
        s.recover(journal)
        assertEquals(3, s.balance())
        assertEquals(0, fresh.size)
        assertEquals(Outcome.DUPLICATE, s.apply(Event("a", Kind.DEPOSIT, 5)))
        assertEquals(3, s.balance())
    }
}
