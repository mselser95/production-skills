package service.orchestration;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.util.ArrayList;
import java.util.List;
import java.util.function.Supplier;
import org.junit.jupiter.api.Test;
import service.core.Event;
import service.core.Event.Kind;
import service.core.Outcome;

class LedgerServiceTest {
  private static final class Spy implements Telemetry {
    final List<String> calls = new ArrayList<>();

    @Override
    public <T> T span(String name, Supplier<T> body) {
      calls.add("span:" + name);
      return body.get();
    }

    @Override
    public void command(String command, Outcome outcome) {
      calls.add("command:" + command + ":" + outcome);
    }

    @Override
    public void balance(long minorUnits) {
      calls.add("balance:" + minorUnits);
    }
  }

  @Test
  void anAppliedDepositIsJournaledCountedAndPublished() {
    List<Event> journal = new ArrayList<>();
    Spy spy = new Spy();
    LedgerService s = new LedgerService(journal::add, spy);
    assertEquals(Outcome.APPLIED, s.apply(new Event("a", Kind.DEPOSIT, 7)));
    assertEquals(7, s.balance());
    assertEquals(1, journal.size());
    assertEquals(List.of("span:svc.deposit", "balance:7", "command:deposit:APPLIED"), spy.calls);
  }

  @Test
  void aRejectedOrDuplicateCommandIsCountedButNeverJournaled() {
    List<Event> journal = new ArrayList<>();
    Spy spy = new Spy();
    LedgerService s = new LedgerService(journal::add, spy);
    assertEquals(Outcome.REJECTED, s.apply(new Event("a", Kind.WITHDRAW, 1)));
    s.apply(new Event("b", Kind.DEPOSIT, 2));
    assertEquals(Outcome.DUPLICATE, s.apply(new Event("b", Kind.DEPOSIT, 2)));
    assertEquals(1, journal.size());
    assertEquals(2, s.balance());
    assertEquals("span:svc.withdraw", spy.calls.get(0));
    assertEquals("command:withdraw:REJECTED", spy.calls.get(1));
  }

  @Test
  void aFailingJournalLeavesTheStateUnchanged() {
    LedgerService s =
        new LedgerService(
            e -> {
              throw new IllegalStateException("disk");
            },
            new Spy());
    assertThrows(IllegalStateException.class, () -> s.apply(new Event("a", Kind.DEPOSIT, 5)));
    assertEquals(0, s.balance());
  }
}
