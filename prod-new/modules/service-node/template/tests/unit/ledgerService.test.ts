// verifies: units_ledger/journal_before_state, units_ledger/single_writer, units_ledger/recovery_rebuild_from_log
import { describe, expect, it } from "vitest";

import { MemoryStore } from "../../src/adapters/outbound/memoryStore.ts";
import { LedgerService } from "../../src/app/ledgerService.ts";
import { InsufficientFunds, InvalidAmount, RecoveryError } from "../../src/domain/errors.ts";
import { Event, EventType } from "../../src/domain/ledger.ts";
import { Amount } from "../../src/domain/money.ts";
import {
  counterIds,
  FailingStore,
  fixedClock,
  ListStore,
  RecordingRecorder,
} from "../support/fakes.ts";

function make() {
  const recorder = new RecordingRecorder();
  const service = new LedgerService(new MemoryStore(), fixedClock, counterIds(), recorder);
  return { service, recorder };
}

describe("LedgerService", () => {
  it("deposits, withdraws and verifies the conservation invariant", () => {
    const { service } = make();
    service.deposit("10.00");
    service.withdraw("2.50");
    expect(service.balance().format()).toBe("7.50");
    expect(service.verify()).toBe(true);
  });

  it("a repeated event id is applied once", () => {
    const { service } = make();
    service.deposit("5", "e1");
    expect(service.deposit("5", "e1").outcome).toBe("duplicate");
    expect(service.balance().format()).toBe("5.00");
  });

  it("a failing journal leaves the state unchanged", () => {
    const service = new LedgerService(
      new FailingStore(),
      fixedClock,
      counterIds(),
      new RecordingRecorder(),
    );
    expect(() => service.deposit("5")).toThrow("disk full");
    expect(service.balance().minor).toBe(0n);
  });

  it("rebuilds its state from the log on construction", () => {
    const store = new MemoryStore();
    new LedgerService(store, fixedClock, counterIds(), new RecordingRecorder()).deposit("3");
    expect(
      new LedgerService(store, fixedClock, counterIds(), new RecordingRecorder()).balance().minor,
    ).toBe(300n);
  });

  it("records outcomes, the balance gauge and one span per command", () => {
    const { service, recorder } = make();
    service.deposit("1");
    expect(() => service.withdraw("9")).toThrow(InsufficientFunds);
    expect(() => service.deposit("x")).toThrow(InvalidAmount);
    expect(recorder.counters.map((c) => c.labels.outcome)).toEqual([
      "applied",
      "rejected",
      "invalid_amount",
    ]);
    expect(recorder.gauges).toEqual([{ name: "svc_ledger_balance_minor", value: 100n }]);
    expect(recorder.spans).toEqual(["svc.deposit", "svc.withdraw", "svc.deposit"]);
  });

  it("a new service over the same journal has its balance and knows its ids", () => {
    const store = new MemoryStore();
    const first = new LedgerService(store, fixedClock, counterIds(), new RecordingRecorder());
    first.deposit("70", "a");
    first.withdraw("20", "b");
    const second = new LedgerService(store, fixedClock, counterIds(), new RecordingRecorder());
    expect(second.balance().format()).toBe("50.00");
    expect(second.deposit("70", "a").outcome).toBe("duplicate");
    expect(second.withdraw("20", "b").outcome).toBe("duplicate");
    expect(second.balance().format()).toBe("50.00");
    expect(store.load()).toHaveLength(2);
    expect(second.deposit("5", "c").outcome).toBe("applied");
    expect(
      new LedgerService(store, fixedClock, counterIds(), new RecordingRecorder())
        .balance()
        .format(),
    ).toBe("55.00");
  });

  it("the journal is appended before the state advances", () => {
    const store = new ListStore();
    const service = new LedgerService(store, fixedClock, counterIds(), new RecordingRecorder());
    const seen: bigint[] = [];
    store.onAppend = () => seen.push(service.balance().minor);
    service.deposit("10");
    expect(seen).toEqual([0n]);
    expect(service.balance().minor).toBe(1000n);
  });
});

const dep = (id: string, minor: bigint) => new Event(id, EventType.Deposited, new Amount(minor));
const wd = (id: string, minor: bigint) => new Event(id, EventType.Withdrawn, new Amount(minor));
const recoverFrom = (entries: readonly unknown[]) =>
  new LedgerService(new ListStore(entries), fixedClock, counterIds(), new RecordingRecorder());

describe("recovery from a corrupt journal", () => {
  // A distinctive amount per case: the message must never carry it.
  const refused: [string, unknown[], string, string][] = [
    ["an uncovered withdrawal", [dep("a", 5n), wd("w", 9191n)], 'entry 1 (id "w")', "9191"],
    [
      "a deposit past the ceiling",
      [dep("a", 99999999999999999n), dep("b", 7373n)],
      'entry 1 (id "b")',
      "7373",
    ],
    [
      "an empty id",
      [{ id: "", type: EventType.Deposited, amount: new Amount(4242n) }],
      "entry 0",
      "4242",
    ],
    [
      "an oversized id",
      [{ id: "x".repeat(129), type: EventType.Deposited, amount: new Amount(4343n) }],
      "entry 0",
      "4343",
    ],
    [
      "a zero amount",
      [dep("a", 5n), { id: "z", type: EventType.Deposited, amount: new Amount(0n) }],
      'entry 1 (id "z")',
      "0n",
    ],
    [
      "an unknown event type, never read as a withdrawal",
      [dep("a", 9999n), { id: "k", type: "bogus", amount: new Amount(8484n) }],
      'entry 1 (id "k")',
      "8484",
    ],
    ["a duplicate id", [dep("a", 5n), dep("a", 3131n)], 'entry 1 (id "a")', "3131"],
  ];

  it.each(refused)(
    "%s fails recovery naming the entry, never an amount",
    (_why, entries, named, never) => {
      let failure: unknown;
      try {
        recoverFrom(entries);
      } catch (error) {
        failure = error;
      }
      expect(failure).toBeInstanceOf(RecoveryError);
      const message = failure instanceof Error ? failure.message : "";
      expect(message).toContain(named);
      expect(message).not.toContain(never);
    },
  );

  const malformed: [string, unknown][] = [
    ["null", null],
    ["undefined", undefined],
    ["a string", "deposit 5"],
    ["a number", 7],
    ["an empty object", {}],
    ["a missing amount", { id: "q", type: EventType.Deposited }],
    ["an amount of the wrong type", { id: "q", type: EventType.Deposited, amount: 5 }],
    ["an id of the wrong type", { id: 7, type: EventType.Deposited, amount: new Amount(5n) }],
  ];

  it.each(malformed)("a malformed entry (%s) takes the same fault path", (_why, entry) => {
    expect(() => recoverFrom([dep("a", 5n), entry])).toThrow(RecoveryError);
    expect(() => recoverFrom([dep("a", 5n), entry])).toThrow(/entry 1\b/);
  });

  it("an id that is not a valid id is not echoed", () => {
    const bad = { id: "has\nnewline" + "y".repeat(200), type: "x", amount: new Amount(1n) };
    expect(() => recoverFrom([bad])).toThrow(/entry 0 is malformed/);
    expect(() => recoverFrom([bad])).not.toThrow(/newline/);
  });

  it("a clean journal still recovers", () => {
    expect(recoverFrom([dep("a", 70n), wd("b", 20n)]).balance().minor).toBe(50n);
  });
});
