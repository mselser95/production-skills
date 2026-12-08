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
  static class Spy implements Telemetry {
    final List<String> calls = new ArrayList<>();
    boolean failingCounter;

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
    public void commandFailed(String command) {
      calls.add("failed:" + command);
      if (failingCounter) {
        throw new IllegalArgumentException("telemetry");
      }
    }

    @Override
    public void balance(long minorUnits) {
      calls.add("balance:" + minorUnits);
    }
  }

  /**
   * A service that has recovered from an empty journal, with that one report forgotten: where every
   * command test starts.
   */
  static LedgerService serving(EventStore store, Telemetry telemetry, int window) {
    LedgerService s = new LedgerService(store, telemetry, window);
    s.recover(List.of());
    if (telemetry instanceof Spy spy) {
      spy.calls.clear();
    }
    return s;
  }

  static LedgerService serving(EventStore store, Telemetry telemetry) {
    return serving(store, telemetry, LedgerService.DEFAULT_WINDOW);
  }

  @Test
  void anAppliedDepositIsJournaledCountedAndPublished() {
    List<Event> journal = new ArrayList<>();
    Spy spy = new Spy();
    LedgerService s = serving(journal::add, spy);
    assertEquals(Outcome.APPLIED, s.apply(new Event("a", Kind.DEPOSIT, 7)));
    assertEquals(7, s.balance());
    assertEquals(1, journal.size());
    assertEquals(List.of("span:svc.deposit", "balance:7", "command:deposit:APPLIED"), spy.calls);
  }

  @Test
  void aRejectedOrDuplicateCommandIsCountedButNeverJournaled() {
    List<Event> journal = new ArrayList<>();
    Spy spy = new Spy();
    LedgerService s = serving(journal::add, spy);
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
        serving(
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
    LedgerService s = serving(journal::add, new Spy(), 3);
    assertEquals(Outcome.APPLIED, s.apply(dep("a")));
    assertEquals(Outcome.DUPLICATE, s.apply(dep("a")));
    assertEquals(1, s.balance());
    assertEquals(1, journal.size());
  }

  @Test
  void theWindowEvictsTheOldestIdAndAnEvictedIdIsAppliedAgain() {
    List<Event> journal = new ArrayList<>();
    LedgerService s = serving(journal::add, new Spy(), 2);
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
        serving(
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

  private static Event wd(String id, long amount) {
    return new Event(id, Kind.WITHDRAW, amount);
  }

  @Test
  void aRestartedWriterRebuildsTheBalanceAndTheSeenIdsFromTheJournal() {
    List<Event> journal = new ArrayList<>();
    LedgerService before = serving(journal::add, new Spy(), 8);
    assertEquals(Outcome.APPLIED, before.apply(new Event("a", Kind.DEPOSIT, 10)));
    assertEquals(Outcome.APPLIED, before.apply(wd("b", 3)));
    assertEquals(Outcome.APPLIED, before.apply(new Event("c", Kind.DEPOSIT, 5)));
    assertEquals(Outcome.REJECTED, before.apply(wd("d", 100)));
    assertEquals(12, before.balance());
    assertEquals(3, journal.size());

    // the writer dies: nothing of it survives but the journal, and a new one is built over it
    Spy spy = new Spy();
    LedgerService after = new LedgerService(journal::add, spy, 8);
    after.recover(journal);
    assertEquals(12, after.balance());
    // the rebuilt balance is published once, with no span and no command counted
    assertEquals(List.of("balance:12"), spy.calls);
    // every id applied before the restart is a duplicate no-op, whatever its kind
    assertEquals(Outcome.DUPLICATE, after.apply(new Event("a", Kind.DEPOSIT, 10)));
    assertEquals(Outcome.DUPLICATE, after.apply(wd("b", 3)));
    assertEquals(Outcome.DUPLICATE, after.apply(new Event("c", Kind.DEPOSIT, 5)));
    assertEquals(12, after.balance());
    assertEquals(3, journal.size());
    // a rejected command was never journaled, so its id is new and applies once it can
    assertEquals(Outcome.APPLIED, after.apply(new Event("d", Kind.DEPOSIT, 1)));
    assertEquals(Outcome.DUPLICATE, after.apply(new Event("d", Kind.DEPOSIT, 1)));
    assertEquals(13, after.balance());
    assertEquals(4, journal.size());
  }

  @Test
  void afterRecoveryExactlyTheMostRecentIdsAreRememberedInOrder() {
    List<Event> journal = new ArrayList<>();
    for (int i = 0; i < 10; i++) {
      journal.add(dep("e" + i));
    }
    List<Event> after = new ArrayList<>();
    LedgerService s = new LedgerService(after::add, new Spy(), 3);
    s.recover(journal);
    // the window holds e7, e8, e9 and no more: a duplicate hit does not refresh an id
    assertEquals(Outcome.DUPLICATE, s.apply(dep("e7")));
    assertEquals(Outcome.DUPLICATE, s.apply(dep("e8")));
    assertEquals(Outcome.DUPLICATE, s.apply(dep("e9")));
    // the stated limit: the id just outside the window is applied again
    assertEquals(Outcome.APPLIED, s.apply(dep("e6")));
    assertEquals(11, s.balance());
    // e6 pushed the OLDEST (e7) out, not a newer one: window = {e8, e9, e6}
    assertEquals(Outcome.DUPLICATE, s.apply(dep("e8")));
    assertEquals(Outcome.DUPLICATE, s.apply(dep("e9")));
    assertEquals(Outcome.DUPLICATE, s.apply(dep("e6")));
    assertEquals(Outcome.APPLIED, s.apply(dep("e7")));
    assertEquals(12, s.balance());
    assertEquals(2, after.size());
  }

  @Test
  void anIdRepeatedInTheJournalBeyondTheWindowIsReplayedEvenWhenTheWindowGrew() {
    // "a" was applied twice live (it left a window of 1 in between); the journal is the truth
    List<Event> journal = List.of(dep("a"), dep("b"), dep("a"));
    LedgerService s = new LedgerService(e -> {}, new Spy(), 5);
    s.recover(journal);
    assertEquals(3, s.balance());
  }

  @Test
  void anIdJournaledTwiceSitsAtItsLastApplicationAfterRecovery() {
    // live with a window of 1 the journal [a, b, a] is possible (each id left the window before
    // its repeat); rebuilt with a window of 3 the order must be b, a (a at the back)
    List<Event> journal = List.of(dep("a"), dep("b"), dep("a"));
    LedgerService s = new LedgerService(e -> {}, new Spy(), 3);
    s.recover(journal);
    assertEquals(List.of("b", "a"), s.seenIds());
    s.apply(dep("c"));
    s.apply(dep("d"));
    // b was the oldest and left; a, the most recent application of the two, is still remembered
    assertEquals(Outcome.DUPLICATE, s.apply(dep("a")));
    assertEquals(Outcome.APPLIED, s.apply(dep("b")));
  }

  @Test
  void aServiceIsRecoveredOnlyAfterASuccessfulRecover() {
    LedgerService fresh = new LedgerService(e -> {}, new Spy(), 4);
    assertEquals(false, fresh.recovered());
    assertEquals("recovering", fresh.notReadyReason());
    fresh.recover(List.of(dep("a")));
    assertEquals(true, fresh.recovered());
    LedgerService bad = new LedgerService(e -> {}, new Spy(), 4);
    assertThrows(IllegalStateException.class, () -> bad.recover(List.of(wd("a", 1))));
    assertEquals(false, bad.recovered());
    assertEquals("recovery failed", bad.notReadyReason());
  }

  @Test
  void anAppendThatLandedBeforeTheCrashIsVisibleAfterTheRestart() {
    // the entry reached the journal, then the process died before the state, the index or the
    // reply: the caller never saw an outcome, and the journal alone decides what happened
    List<Event> journal = new ArrayList<>();
    LedgerService dying =
        serving(
            e -> {
              journal.add(e);
              throw new IllegalStateException("crash after the append");
            },
            new Spy(),
            4);
    assertThrows(IllegalStateException.class, () -> dying.apply(new Event("a", Kind.DEPOSIT, 5)));
    LedgerService after = new LedgerService(journal::add, new Spy(), 4);
    after.recover(journal);
    assertEquals(5, after.balance());
    assertEquals(Outcome.DUPLICATE, after.apply(new Event("a", Kind.DEPOSIT, 5)));
    assertEquals(1, journal.size());
  }

  @Test
  void aFailedAppendIsCountedAsAFailedCommandAndNothingElse() {
    Spy spy = new Spy();
    LedgerService s =
        serving(
            e -> {
              throw new IllegalStateException("disk");
            },
            spy,
            4);
    spy.calls.clear();
    assertThrows(IllegalStateException.class, () -> s.apply(new Event("a", Kind.DEPOSIT, 5)));
    assertEquals(0, s.balance());
    assertEquals(List.of("span:svc.deposit", "failed:deposit"), spy.calls);
    assertThrows(IllegalStateException.class, () -> s.apply(new Event("a", Kind.DEPOSIT, 5)));
    assertEquals(
        List.of("span:svc.deposit", "failed:deposit", "span:svc.deposit", "failed:deposit"),
        spy.calls);
  }

  @Test
  void aFailingCounterNeverReplacesTheJournalsException() {
    Spy spy = new Spy();
    spy.failingCounter = true;
    LedgerService s =
        serving(
            e -> {
              throw new IllegalStateException("disk");
            },
            spy,
            4);
    IllegalStateException thrown =
        assertThrows(IllegalStateException.class, () -> s.apply(new Event("a", Kind.DEPOSIT, 5)));
    assertEquals("disk", thrown.getMessage());
    assertEquals(1, thrown.getSuppressed().length);
    assertEquals("telemetry", thrown.getSuppressed()[0].getMessage());
    assertEquals(0, s.balance());
  }

  @Test
  void theJournalIsAppendedBeforeTheStateAdvances() {
    LedgerService[] holder = new LedgerService[1];
    long[] seenInsideAppend = {-1};
    holder[0] = serving(e -> seenInsideAppend[0] = holder[0].balance(), new Spy(), 4);
    holder[0].apply(new Event("a", Kind.DEPOSIT, 5));
    // while the append runs the state is still the old one: state-then-append would show 5
    assertEquals(0, seenInsideAppend[0]);
    assertEquals(5, holder[0].balance());
  }

  @Test
  void aCorruptJournalFailsTheRecoveryAndTheServiceDoesNotServe() {
    List<List<Event>> corrupt =
        List.of(
            List.of(dep("a"), wd("b", 5)),
            List.of(dep("a"), new Event("", Kind.DEPOSIT, 1)),
            List.of(dep("a"), new Event("b", Kind.DEPOSIT, -1)));
    for (List<Event> journal : corrupt) {
      Spy spy = new Spy();
      LedgerService s = new LedgerService(e -> {}, spy, 4);
      IllegalStateException e = assertThrows(IllegalStateException.class, () -> s.recover(journal));
      String message = String.valueOf(e.getMessage());
      assertTrue(message.startsWith("corrupt journal: entry 1 "), message);
      // no half-rebuilt ledger is published or served
      assertEquals(List.of(), spy.calls);
      assertThrows(IllegalStateException.class, s::balance);
      assertThrows(IllegalStateException.class, () -> s.apply(dep("z")));
    }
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
        serving(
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

  @Test
  void aServiceThatHasNotRecoveredRefusesApplyAndBalanceAndJournalsNothing() {
    List<Event> journal = new ArrayList<>();
    LedgerService s = new LedgerService(journal::add, new Spy(), 4);
    assertThrows(IllegalStateException.class, () -> s.apply(dep("a")));
    assertThrows(IllegalStateException.class, s::balance);
    assertEquals(0, journal.size());
    assertEquals(false, s.recovered());
    s.recover(List.of());
    assertEquals(Outcome.APPLIED, s.apply(dep("a")));
    assertEquals(1, s.balance());
  }

  @Test
  void aRecoverThatThrowsInsideTheFoldLeavesTheServiceNotServing() {
    Spy failing =
        new Spy() {
          @Override
          public void balance(long minorUnits) {
            throw new IllegalArgumentException("telemetry");
          }
        };
    LedgerService s = new LedgerService(e -> {}, failing, 4);
    assertThrows(IllegalArgumentException.class, () -> s.recover(List.of(dep("a"))));
    assertThrows(IllegalStateException.class, () -> s.apply(dep("c")));
    assertThrows(IllegalStateException.class, s::balance);
    assertEquals(false, s.recovered());
  }

  @Test
  void aSecondRecoverOnAHealthyServiceThrowsAndLeavesItExactlyAsItWas() {
    LedgerService s = new LedgerService(e -> {}, new Spy(), 4);
    s.recover(List.of(dep("a")));
    assertThrows(IllegalStateException.class, () -> s.recover(List.of(dep("b"))));
    assertEquals(true, s.recovered());
    assertEquals(1, s.balance());
    assertEquals(Outcome.APPLIED, s.apply(dep("c")));
    // a recover after a command on a recovered service is the same refusal
    assertThrows(IllegalStateException.class, () -> s.recover(List.of(dep("d"))));
    assertEquals(true, s.recovered());
    assertEquals(2, s.balance());
  }

  @Test
  void aFailedRecoveryStaysFailedAfterASecondCall() {
    LedgerService s = new LedgerService(e -> {}, new Spy(), 4);
    assertThrows(IllegalStateException.class, () -> s.recover(List.of(wd("w", 1))));
    assertThrows(IllegalStateException.class, () -> s.recover(List.of()));
    assertEquals(false, s.recovered());
    assertEquals("recovery failed", s.notReadyReason());
    assertThrows(IllegalStateException.class, s::balance);
    assertThrows(IllegalStateException.class, () -> s.apply(dep("c")));
  }
}
