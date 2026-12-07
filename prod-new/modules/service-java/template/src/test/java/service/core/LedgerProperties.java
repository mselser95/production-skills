package service.core;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.List;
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
    long expected = 0;
    for (Event e : events) {
      Decision d = l.decide(e);
      if (d.outcome() == Outcome.APPLIED) {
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
    for (Event e : events) {
      Decision first = l.decide(e);
      l = first.next();
      Decision again = l.decide(e);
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
    for (Event e : events) {
      Decision d = live.decide(e);
      if (d.outcome() == Outcome.APPLIED) {
        replay = replay.decide(e).next();
      }
      live = d.next();
    }
    assertEquals(live.balance(), replay.balance());
  }
}
