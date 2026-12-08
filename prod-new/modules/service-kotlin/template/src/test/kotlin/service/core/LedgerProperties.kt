package service.core

import net.jqwik.api.Arbitraries
import net.jqwik.api.Arbitrary
import net.jqwik.api.ForAll
import net.jqwik.api.Property
import net.jqwik.api.Provide
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue

class LedgerProperties {
    @Provide
    fun events(): Arbitrary<List<Event>> {
        val one: Arbitrary<Event> =
            Arbitraries.integers().between(0, 6).flatMap { id ->
                Arbitraries.of(*Kind.entries.toTypedArray()).flatMap { k ->
                    Arbitraries.longs().between(-2, 50).map { n -> Event("e$id", k, n) }
                }
            }
        return one.list().ofMaxSize(40)
    }

    @Property
    fun anySequenceConservesAndNeverGoesNegative(
        @ForAll("events") events: List<Event>,
    ) {
        var l = Ledger.empty()
        var expected = 0L
        for (e in events) {
            val d = l.decide(e)
            if (d.outcome == Outcome.APPLIED) {
                expected += if (e.kind == Kind.DEPOSIT) e.amount else -e.amount
            }
            l = d.next
            assertTrue(l.balance >= 0)
        }
        assertEquals(expected, l.balance)
    }

    @Property
    fun reapplyingAnAdmittedEventChangesNothing(
        @ForAll("events") events: List<Event>,
    ) {
        var l = Ledger.empty()
        for (e in events) {
            val first = l.decide(e)
            l = first.next
            val again = l.decide(e)
            if (first.outcome == Outcome.APPLIED) {
                assertEquals(Outcome.DUPLICATE, again.outcome)
            }
            assertEquals(l.balance, again.next.balance)
        }
    }

    @Property
    fun replayingTheAppliedLogRebuildsTheState(
        @ForAll("events") events: List<Event>,
    ) {
        var live = Ledger.empty()
        var replay = Ledger.empty()
        for (e in events) {
            val d = live.decide(e)
            if (d.outcome == Outcome.APPLIED) {
                replay = replay.decide(e).next
            }
            live = d.next
        }
        assertEquals(live.balance, replay.balance)
    }
}
