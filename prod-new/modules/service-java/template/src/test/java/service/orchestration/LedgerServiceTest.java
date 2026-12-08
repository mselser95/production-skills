package service.orchestration;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.Supplier;
import org.junit.jupiter.api.Test;
import service.core.Event;
import service.core.Event.Kind;
import service.core.Outcome;

class LedgerServiceTest {
  private static class Spy implements Telemetry {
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

  private static Event dep(String id) {
    return new Event(id, Kind.DEPOSIT, 1);
  }

  @Test
  void aDuplicateInsideTheWindowIsRefusedAndNeverApplied() {
    List<Event> journal = new ArrayList<>();
    LedgerService s = new LedgerService(journal::add, new Spy(), 3);
    assertEquals(Outcome.APPLIED, s.apply(dep("a")));
    assertEquals(Outcome.DUPLICATE, s.apply(dep("a")));
    assertEquals(1, s.balance());
    assertEquals(1, journal.size());
  }

  @Test
  void theWindowEvictsTheOldestIdAndAnEvictedIdIsAppliedAgain() {
    List<Event> journal = new ArrayList<>();
    LedgerService s = new LedgerService(journal::add, new Spy(), 2);
    s.apply(dep("a"));
    s.apply(dep("b"));
    s.apply(dep("c"));
    // window = {b, c}: "a" fell out (documented: a retry older than the window is treated as new)
    assertEquals(Outcome.DUPLICATE, s.apply(dep("b")));
    assertEquals(Outcome.DUPLICATE, s.apply(dep("c")));
    assertEquals(3, s.balance());
    assertEquals(Outcome.APPLIED, s.apply(dep("a")));
    assertEquals(4, s.balance());
    assertEquals(4, journal.size());
  }

  @Test
  void theWindowMustHoldAtLeastOneId() {
    assertThrows(IllegalArgumentException.class, () -> new LedgerService(e -> {}, new Spy(), 0));
  }

  @Test
  void aFailedAppendLeavesTheIdUnseenSoARetryApplies() {
    boolean[] failing = {true};
    List<Event> journal = new ArrayList<>();
    LedgerService s =
        new LedgerService(
            e -> {
              if (failing[0]) {
                throw new IllegalStateException("disk");
              }
              journal.add(e);
            },
            new Spy(),
            4);
    assertThrows(IllegalStateException.class, () -> s.apply(dep("a")));
    failing[0] = false;
    assertEquals(Outcome.APPLIED, s.apply(dep("a")));
    assertEquals(1, s.balance());
    assertEquals(1, journal.size());
  }

  @Test
  void aCrashBetweenTheAppendAndTheIndexUpdateDoesNotDoubleApplyOnReplay() {
    // the event reached the journal, the process died before the index (and the state) saw it:
    // the journal is the source of truth, so recovery rebuilds both from it
    List<Event> journal = new ArrayList<>(List.of(new Event("a", Kind.DEPOSIT, 5)));
    List<Event> after = new ArrayList<>();
    Spy spy = new Spy();
    LedgerService s = new LedgerService(after::add, spy, 4);
    s.recover(journal);
    assertEquals(5, s.balance());
    // the rebuilt balance is published once, with no span and no command counted
    assertEquals(List.of("balance:5"), spy.calls);
    assertEquals(Outcome.DUPLICATE, s.apply(new Event("a", Kind.DEPOSIT, 5)));
    assertEquals(5, s.balance());
    assertEquals(0, after.size());
  }

  @Test
  void recoveryKeepsOnlyTheMostRecentIdsOfALongJournal() {
    List<Event> journal = new ArrayList<>();
    for (int i = 0; i < 10; i++) {
      journal.add(dep("e" + i));
    }
    LedgerService s = new LedgerService(e -> {}, new Spy(), 3);
    s.recover(journal);
    assertEquals(10, s.balance());
    assertEquals(Outcome.DUPLICATE, s.apply(dep("e9")));
    assertEquals(Outcome.APPLIED, s.apply(dep("e0")));
  }

  @Test
  void twoThreadsSubmittingTheSameIdApplyItOnce() throws Exception {
    CountDownLatch inAppend = new CountDownLatch(1);
    CountDownLatch release = new CountDownLatch(1);
    AtomicInteger appends = new AtomicInteger();
    AtomicInteger spans = new AtomicInteger();
    Spy gate =
        new Spy() {
          @Override
          public <T> T span(String name, Supplier<T> body) {
            spans.incrementAndGet();
            return super.span(name, body);
          }
        };
    LedgerService s =
        new LedgerService(
            e -> {
              appends.incrementAndGet();
              inAppend.countDown();
              try {
                release.await(30, TimeUnit.SECONDS);
              } catch (InterruptedException ex) {
                Thread.currentThread().interrupt();
              }
            },
            gate,
            4);
    Outcome[] out = new Outcome[2];
    Thread a = new Thread(() -> out[0] = s.apply(dep("x")));
    Thread b = new Thread(() -> out[1] = s.apply(dep("x")));
    a.start();
    assertTrue(inAppend.await(10, TimeUnit.SECONDS));
    b.start();
    // B either blocks on the service lock (correct) or gets past it while A is still journaling
    // (a lost lock: it then re-decides the same id); only after that is A released
    long deadline = System.nanoTime() + 10_000_000_000L;
    while (b.getState() != Thread.State.BLOCKED
        && spans.get() < 2
        && System.nanoTime() < deadline) {
      Thread.onSpinWait();
    }
    release.countDown();
    a.join();
    b.join();
    assertEquals(Outcome.APPLIED, out[0]);
    assertEquals(Outcome.DUPLICATE, out[1]);
    assertEquals(1, appends.get());
    assertEquals(1, s.balance());
  }
}
