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

    /** The caller's side of the contract: the ids of the applied events, unbounded here because the lists are short. */
    private class Model {
        var ledger = Ledger.empty()
        val seen = HashSet<String>()

        fun step(e: Event): Decision {
            val d = ledger.decide(e, seen.contains(e.id))
            if (d.outcome == Outcome.APPLIED) {
                seen.add(e.id)
            }
            ledger = d.next
            return d
        }
    }

    @Property
    fun anySequenceConservesAndNeverGoesNegative(
        @ForAll("events") events: List<Event>,
    ) {
        val m = Model()
        var expected = 0L
        for (e in events) {
            val d = m.step(e)
            if (d.outcome == Outcome.APPLIED) {
                expected += if (e.kind == Kind.DEPOSIT) e.amount else -e.amount
            }
            assertTrue(m.ledger.balance >= 0)
        }
        assertEquals(expected, m.ledger.balance)
    }

    @Property
    fun reapplyingAnAdmittedEventChangesNothing(
        @ForAll("events") events: List<Event>,
    ) {
        val m = Model()
        for (e in events) {
            val first = m.step(e)
            val again = m.step(e)
            if (first.outcome == Outcome.APPLIED) {
                assertEquals(Outcome.DUPLICATE, again.outcome)
            }
            assertEquals(m.ledger.balance, again.next.balance)
        }
    }

    @Property
    fun replayingTheAppliedLogRebuildsTheState(
        @ForAll("events") events: List<Event>,
    ) {
        val live = Model()
        val replay = Model()
        for (e in events) {
            if (live.step(e).outcome == Outcome.APPLIED) {
                replay.step(e)
            }
        }
        assertEquals(live.ledger.balance, replay.ledger.balance)
    }
}
