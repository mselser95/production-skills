package service.orchestration

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import service.core.Event
import service.core.Kind
import service.core.Outcome
import java.util.concurrent.atomic.AtomicReference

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

    private fun dep(
        id: String,
        amount: Long,
    ) = Event(id, Kind.DEPOSIT, amount)

    private fun wd(
        id: String,
        amount: Long,
    ) = Event(id, Kind.WITHDRAW, amount)

    @Test
    fun aNewServiceOverTheSameJournalHasTheBalanceAndRefusesAnIdAppliedBeforeTheRestart() {
        val journal = ArrayList<Event>()
        val before = LedgerService({ journal.add(it) }, Spy(), 10)
        before.apply(dep("a", 5))
        before.apply(wd("b", 2))
        val spy = Spy()
        val after = LedgerService({ journal.add(it) }, spy, 10)
        after.recover(journal)
        assertEquals(3, after.balance())
        assertEquals(listOf("balance:3"), spy.calls)
        assertEquals(Outcome.DUPLICATE, after.apply(dep("a", 5)))
        assertEquals(Outcome.DUPLICATE, after.apply(wd("b", 2)))
        assertEquals(3, after.balance())
        assertEquals(2, journal.size)
        assertEquals(Outcome.APPLIED, after.apply(dep("c", 4)))
        assertEquals(7, after.balance())
        assertEquals(3, journal.size)
    }

    @Test
    fun theJournalIsAppendedBeforeTheStateAdvances() {
        val seenByTheAppend = ArrayList<Long>()
        val box = AtomicReference<LedgerService>()
        val s = LedgerService({ seenByTheAppend.add(box.get().balance()) }, Spy())
        box.set(s)
        s.apply(dep("a", 5))
        s.apply(dep("b", 2))
        // at append time the balance is still the old one: a crash after the append and before the update replays to the journal's state
        assertEquals(listOf(0L, 5L), seenByTheAppend)
        assertEquals(7, s.balance())
    }

    @Test
    fun aCorruptJournalFailsRecoveryNamingTheEntryAndNoAmountThenTheServiceRefusesEverything() {
        val spy = Spy()
        val s = LedgerService({ }, spy, 10)
        val thrown = assertThrows(IllegalStateException::class.java) { s.recover(listOf(dep("a", 5), wd("b", 987654))) }
        val msg = thrown.message.orEmpty()
        assertTrue(msg.contains("entry 1") && msg.contains("id=b"), msg)
        assertFalse(msg.contains("987654") || msg.contains("5"), msg)
        // nothing is published, and the service neither applies nor answers a balance from half a journal
        assertEquals(emptyList<String>(), spy.calls)
        assertThrows(IllegalStateException::class.java) { s.apply(dep("c", 1)) }
        assertThrows(IllegalStateException::class.java) { s.balance() }
        assertFalse(s.recovered())
        assertEquals(emptyList<String>(), spy.calls)
    }

    @Test
    fun anInvalidJournalEntryFailsRecoveryToo() {
        val s = LedgerService({ }, Spy(), 10)
        val thrown = assertThrows(IllegalStateException::class.java) { s.recover(listOf(dep("a", 1), dep("b", 0))) }
        assertTrue(thrown.message.orEmpty().contains("entry 1"), thrown.message)
        assertThrows(IllegalStateException::class.java) { s.balance() }
    }

    @Test
    fun replayAppliesEveryJournalEntryEvenWhenAnIdIsInItTwiceAndTheWindowIsLargerNow() {
        // live window 1: "a" left the window when "b" was applied, so applying "a" again was legitimate and journaled
        val journal = ArrayList<Event>()
        val live = LedgerService({ journal.add(it) }, Spy(), 1)
        assertEquals(Outcome.APPLIED, live.apply(dep("a", 1)))
        assertEquals(Outcome.APPLIED, live.apply(dep("b", 1)))
        assertEquals(Outcome.APPLIED, live.apply(dep("a", 1)))
        assertEquals(3, live.balance())
        val s = LedgerService({ }, Spy(), 3)
        s.recover(journal)
        assertEquals(3, s.balance())
    }

    @Test
    fun anIdJournaledTwiceSitsAtTheBackOfTheWindowAfterRecovery() {
        val journal = listOf(dep("a", 1), dep("b", 1), dep("a", 1))
        val s = LedgerService({ }, Spy(), 3)
        s.recover(journal)
        assertEquals(Outcome.APPLIED, s.apply(dep("c", 1)))
        // the window holds [b, a, c]; "d" evicts "b", not the recent "a"
        assertEquals(Outcome.APPLIED, s.apply(dep("d", 1)))
        assertEquals(Outcome.DUPLICATE, s.apply(dep("a", 1)))
        assertEquals(Outcome.APPLIED, s.apply(dep("b", 1)))
        assertEquals(6, s.balance())
    }

    @Test
    fun recoverAfterAnAppliedCommandOrASecondRecoverFailsFastAndChangesNothing() {
        val s = LedgerService({ }, Spy(), 10)
        s.apply(dep("a", 5))
        assertThrows(IllegalStateException::class.java) { s.recover(listOf(dep("b", 7))) }
        assertEquals(5, s.balance())
        assertEquals(Outcome.APPLIED, s.apply(dep("b", 7)))
        val t = LedgerService({ }, Spy(), 10)
        t.recover(listOf(dep("a", 5)))
        assertThrows(IllegalStateException::class.java) { t.recover(listOf(dep("b", 7))) }
        assertEquals(5, t.balance())
        assertTrue(t.recovered())
    }

    @Test
    fun recoveredIsFalseUntilRecoveryHasSucceeded() {
        val s = LedgerService({ }, Spy(), 10)
        assertFalse(s.recovered())
        s.recover(emptyList())
        assertTrue(s.recovered())
    }
}
