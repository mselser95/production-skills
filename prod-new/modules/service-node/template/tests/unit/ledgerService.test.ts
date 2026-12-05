// verifies: units_ledger/journal_before_state, units_ledger/single_writer
import { describe, expect, it } from "vitest";

import { MemoryStore } from "../../src/adapters/outbound/memoryStore.ts";
import { LedgerService } from "../../src/app/ledgerService.ts";
import { InsufficientFunds, InvalidAmount } from "../../src/domain/errors.ts";
import { counterIds, FailingStore, fixedClock, RecordingRecorder } from "../support/fakes.ts";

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
});
