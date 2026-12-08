package service.orchestration;

import static org.junit.jupiter.api.Assertions.assertEquals;

import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import net.jqwik.api.Arbitraries;
import net.jqwik.api.Arbitrary;
import net.jqwik.api.ForAll;
import net.jqwik.api.Property;
import net.jqwik.api.Provide;
import service.core.Event;
import service.core.Event.Kind;
import service.core.Outcome;

class RecoveryWindowProperties {
  @Provide
  Arbitrary<List<String>> ids() {
    return Arbitraries.integers().between(0, 7).map(i -> "e" + i).list().ofMaxSize(40);
  }

  private static Event dep(String id) {
    return new Event(id, Kind.DEPOSIT, 1);
  }

  /** Applies the history live; returns the journal (what was APPLIED) and the live service. */
  private static LedgerService live(List<String> history, int window, List<Event> journal) {
    LedgerService s = new LedgerService(journal::add, new LedgerServiceTest.Spy(), window);
    s.recover(List.of());
    for (String id : history) {
      s.apply(dep(id));
    }
    return s;
  }

  @Property
  void recoveryWithTheSameWindowRebuildsTheLiveWindowInOrder(
      @ForAll("ids") List<String> history,
      @ForAll @net.jqwik.api.constraints.IntRange(min = 1, max = 5) int window) {
    List<Event> journal = new ArrayList<>();
    LedgerService live = live(history, window, journal);
    LedgerService rebuilt = new LedgerService(e -> {}, new LedgerServiceTest.Spy(), window);
    rebuilt.recover(journal);
    assertEquals(live.seenIds(), rebuilt.seenIds());
    assertEquals(live.balance(), rebuilt.balance());
  }

  @Property
  void recoveryWithALargerWindowKeepsTheLastDistinctIdsByLastOccurrence(
      @ForAll("ids") List<String> history,
      @ForAll @net.jqwik.api.constraints.IntRange(min = 1, max = 3) int window,
      @ForAll @net.jqwik.api.constraints.IntRange(min = 4, max = 9) int larger) {
    List<Event> journal = new ArrayList<>();
    live(history, window, journal);
    LedgerService rebuilt = new LedgerService(e -> {}, new LedgerServiceTest.Spy(), larger);
    rebuilt.recover(journal);
    // model: distinct ids ordered by their LAST journaled application, newest `larger` kept
    LinkedHashSet<String> byLast = new LinkedHashSet<>();
    for (Event e : journal) {
      byLast.remove(e.id());
      byLast.add(e.id());
    }
    List<String> model = new ArrayList<>(byLast);
    List<String> expected = model.subList(Math.max(0, model.size() - larger), model.size());
    assertEquals(expected, rebuilt.seenIds());
    assertEquals(journal.size(), rebuilt.balance());
    if (!expected.isEmpty()) {
      assertEquals(Outcome.DUPLICATE, rebuilt.apply(dep(expected.get(expected.size() - 1))));
    }
  }
}
