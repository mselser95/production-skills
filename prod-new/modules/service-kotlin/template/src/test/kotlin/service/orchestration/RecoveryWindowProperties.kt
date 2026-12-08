package service.orchestration

import net.jqwik.api.Arbitraries
import net.jqwik.api.Arbitrary
import net.jqwik.api.ForAll
import net.jqwik.api.Property
import net.jqwik.api.Provide
import net.jqwik.api.constraints.IntRange
import org.junit.jupiter.api.Assertions.assertEquals
import service.core.Event
import service.core.Kind
import service.core.Outcome

class RecoveryWindowProperties {
    @Provide
    fun ids(): Arbitrary<List<String>> =
        Arbitraries
            .integers()
            .between(0, 7)
            .map { "e$it" }
            .list()
            .ofMaxSize(40)

    private class Quiet : Telemetry {
        override fun <T> span(
            name: String,
            body: () -> T,
        ): T = body()

        override fun command(
            command: String,
            outcome: Outcome,
        ) = Unit

        override fun commandFailed(command: String) = Unit

        override fun balance(minorUnits: Long) = Unit
    }

    private fun dep(id: String) = Event(id, Kind.DEPOSIT, 1)

    /** Applies the history live and returns the live service; `journal` receives what was APPLIED. */
    private fun live(
        history: List<String>,
        window: Int,
        journal: MutableList<Event>,
    ): LedgerService {
        val s = LedgerService({ journal.add(it) }, Quiet(), window)
        s.recover(emptyList())
        for (id in history) {
            s.apply(dep(id))
        }
        return s
    }

    /**
     * With the live window's size, recovery reproduces the live window's content and order and the live balance. This is NOT
     * the guard for move-to-back: with the same window a journal never holds an id that is still inside it, so a plain add
     * would pass too; `anIdJournaledTwiceSitsAtTheBackOfTheWindowAfterRecovery` and the next property guard that.
     */
    @Property
    fun recoveryWithTheSameWindowRebuildsTheLiveWindowInOrder(
        @ForAll("ids") history: List<String>,
        @ForAll @IntRange(min = 1, max = 5) window: Int,
    ) {
        val journal = ArrayList<Event>()
        val live = live(history, window, journal)
        val rebuilt = LedgerService({ }, Quiet(), window)
        rebuilt.recover(journal)
        assertEquals(live.seenIds(), rebuilt.seenIds())
        assertEquals(live.balance(), rebuilt.balance())
    }

    /** With a larger window the rebuilt window holds the last N distinct ids ordered by LAST occurrence: where move-to-back matters. */
    @Property
    fun recoveryWithALargerWindowKeepsTheLastDistinctIdsByLastOccurrence(
        @ForAll("ids") history: List<String>,
        @ForAll @IntRange(min = 1, max = 3) window: Int,
        @ForAll @IntRange(min = 4, max = 9) larger: Int,
    ) {
        val journal = ArrayList<Event>()
        live(history, window, journal)
        val rebuilt = LedgerService({ }, Quiet(), larger)
        rebuilt.recover(journal)
        val byLast = LinkedHashSet<String>()
        for (e in journal) {
            byLast.remove(e.id)
            byLast.add(e.id)
        }
        val expected = byLast.toList().takeLast(larger)
        assertEquals(expected, rebuilt.seenIds())
        assertEquals(journal.size.toLong(), rebuilt.balance())
        if (expected.isNotEmpty()) {
            assertEquals(Outcome.DUPLICATE, rebuilt.apply(dep(expected.last())))
        }
    }
}
