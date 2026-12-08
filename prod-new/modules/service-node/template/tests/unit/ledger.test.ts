// verifies: units_ledger/no_overdraft, units_ledger/event_validity
import { describe, expect, it } from "vitest";

import { InsufficientFunds, InvalidEvent, ZeroAmount } from "../../src/domain/errors.ts";
import {
  apply,
  emptyState,
  Event,
  EventType,
  MAX_EVENT_ID_LENGTH,
  Outcome,
} from "../../src/domain/ledger.ts";
import { Amount } from "../../src/domain/money.ts";
import { forgedEvent } from "../support/ledgerFold.ts";

const ev = (id: string, type: EventType, minor: bigint): Event =>
  new Event(id, type, new Amount(minor));

describe("ledger", () => {
  it("an uncovered withdrawal raises and leaves the state alone", () => {
    const funded = apply(emptyState(), ev("a", EventType.Deposited, 100n)).state;
    expect(() => apply(funded, ev("b", EventType.Withdrawn, 101n))).toThrow(InsufficientFunds);
    expect(funded.balance.minor).toBe(100n);
    expect(funded.version).toBe(1);
  });

  it("a repeated id is a duplicate with no economic effect", () => {
    const once = apply(emptyState(), ev("a", EventType.Deposited, 100n));
    const twice = apply(once.state, ev("a", EventType.Deposited, 100n));
    expect(twice.outcome).toBe(Outcome.Duplicate);
    expect(twice.state).toBe(once.state);
  });

  it("an event needs a bounded non-empty id", () => {
    expect(() => ev("", EventType.Deposited, 1n)).toThrow(InvalidEvent);
    expect(() => ev("x".repeat(MAX_EVENT_ID_LENGTH + 1), EventType.Deposited, 1n)).toThrow(
      InvalidEvent,
    );
    expect(ev("x".repeat(MAX_EVENT_ID_LENGTH), EventType.Deposited, 1n).id).toHaveLength(128);
  });

  it("a zero amount is not an event", () => {
    expect(() => ev("a", EventType.Deposited, 0n)).toThrow(ZeroAmount);
  });

  it("an event type outside the enum is refused at construction", () => {
    for (const type of ["refund", "Deposited", "DEPOSITED", "", " withdrawn", undefined, null, 1]) {
      const build = (): void => {
        Reflect.construct(Event, ["a", type, new Amount(1n)]);
      };
      expect(build, String(type)).toThrow(InvalidEvent);
    }
  });

  it("apply refuses an event that bypassed the constructor with an unknown type, never a withdrawal", () => {
    const funded = apply(emptyState(), ev("a", EventType.Deposited, 100n)).state;
    for (const type of ["refund", "Deposited", "", undefined, null, 1]) {
      const forged = forgedEvent("b", type, new Amount(40n));
      expect(() => apply(funded, forged), String(type)).toThrow(InvalidEvent);
    }
    expect(funded.balance.minor).toBe(100n);
    expect(funded.version).toBe(1);
  });
});
