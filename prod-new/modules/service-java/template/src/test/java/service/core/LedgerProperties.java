package service.core;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.HashSet;
import java.util.List;
import java.util.Set;
import net.jqwik.api.Arbitraries;
import net.jqwik.api.Arbitrary;
import net.jqwik.api.ForAll;
import net.jqwik.api.Property;
import net.jqwik.api.Provide;
import service.core.Event.Kind;

class LedgerProperties {
  @Provide
  Arbitrary<List<Event>> events() {
    Arbitrary<Event> one =
        Arbitraries.integers()
            .between(0, 6)
            .flatMap(id ->
                Arbitraries.of(Kind.values())
                    .flatMap(k ->
                        Arbitraries.longs().between(-2, 50).map(n -> new Event("e" + id, k, n))));
    return one.list().ofMaxSize(40);
  }

  @Property
  void anySequenceConservesAndNeverGoesNegative(@ForAll("events") List<Event> events) {
    Ledger l = Ledger.empty();
    Set<String> seen = new HashSet<>();
    long expected = 0;
    for (Event e : events) {
      Decision d = l.decide(e, seen.contains(e.id()));
      if (d.outcome() == Outcome.APPLIED) {
        seen.add(e.id());
        expected += e.kind() == Kind.DEPOSIT ? e.amount() : -e.amount();
      }
      l = d.next();
      assertTrue(l.balance() >= 0);
    }
    assertEquals(expected, l.balance());
  }

  @Property
  void reapplyingAnAdmittedEventChangesNothing(@ForAll("events") List<Event> events) {
    Ledger l = Ledger.empty();
    Set<String> seen = new HashSet<>();
    for (Event e : events) {
      Decision first = l.decide(e, seen.contains(e.id()));
      l = first.next();
      if (first.outcome() == Outcome.APPLIED) {
        seen.add(e.id());
      }
      Decision again = l.decide(e, seen.contains(e.id()));
      if (first.outcome() == Outcome.APPLIED) {
        assertEquals(Outcome.DUPLICATE, again.outcome());
      }
      assertEquals(l.balance(), again.next().balance());
    }
  }

  @Property
  void replayingTheAppliedLogRebuildsTheState(@ForAll("events") List<Event> events) {
    Ledger live = Ledger.empty();
    Ledger replay = Ledger.empty();
    Set<String> seen = new HashSet<>();
    Set<String> replayed = new HashSet<>();
    for (Event e : events) {
      Decision d = live.decide(e, seen.contains(e.id()));
      if (d.outcome() == Outcome.APPLIED) {
        seen.add(e.id());
        replay = replay.decide(e, replayed.contains(e.id())).next();
        replayed.add(e.id());
      }
      live = d.next();
    }
    assertEquals(live.balance(), replay.balance());
  }
}
