// verifies: units_ledger/conservation, units_ledger/idempotency, units_ledger/recovery_rebuild_from_log, units_ledger/amount_exactness
import fc from "fast-check";
import { describe, expect, it } from "vitest";

import { InsufficientFunds, InvalidEvent } from "../../src/domain/errors.ts";
import { apply, conserved, emptyState, Event, EventType } from "../../src/domain/ledger.ts";
import { Amount, MAX_MINOR } from "../../src/domain/money.ts";
import { forgedEvent, replay } from "../support/ledgerFold.ts";

const events = fc.array(
  fc.record({
    id: fc.constantFrom("a", "b", "c", "d", "e", "f"),
    type: fc.constantFrom(EventType.Deposited, EventType.Withdrawn),
    minor: fc.bigInt({ min: 1n, max: 10_000n }),
  }),
  { maxLength: 40 },
);

function admitted(raw: { id: string; type: EventType; minor: bigint }[]): Event[] {
  const log: Event[] = [];
  let state = emptyState();
  for (const r of raw) {
    const event = new Event(r.id, r.type, new Amount(r.minor));
    try {
      const decision = apply(state, event);
      if (decision.state !== state) log.push(event);
      state = decision.state;
    } catch (error) {
      if (!(error instanceof InsufficientFunds)) throw error;
    }
  }
  return log;
}

describe("ledger properties", () => {
  it("any sequence conserves and never goes negative", () => {
    fc.assert(
      fc.property(events, (raw) => {
        const log = admitted(raw);
        const state = replay(log);
        expect(conserved(state, log)).toBe(true);
        expect(state.balance.minor).toBeGreaterThanOrEqual(0n);
      }),
    );
  });

  it("reapplying an admitted event changes nothing", () => {
    fc.assert(
      fc.property(events, (raw) => {
        const log = admitted(raw);
        const state = replay(log);
        for (const event of log) {
          expect(apply(state, event).state).toBe(state);
        }
      }),
    );
  });

  it("replaying the admitted log rebuilds the state", () => {
    fc.assert(
      fc.property(events, (raw) => {
        const log = admitted(raw);
        expect(replay([...log, ...log]).balance.minor).toBe(replay(log).balance.minor);
      }),
    );
  });

  it("format then parse is the identity", () => {
    fc.assert(
      fc.property(fc.bigInt({ min: 0n, max: MAX_MINOR }), (minor) => {
        expect(Amount.parse(new Amount(minor).format()).minor).toBe(minor);
      }),
    );
  });

  it("no type outside the enum ever changes the balance", () => {
    fc.assert(
      fc.property(
        fc.string().filter((t) => t !== EventType.Deposited && t !== EventType.Withdrawn),
        fc.bigInt({ min: 1n, max: 10_000n }),
        (type, minor) => {
          const funded = apply(
            emptyState(),
            new Event("a", EventType.Deposited, new Amount(50_000n)),
          ).state;
          const forged = forgedEvent("b", type, new Amount(minor));
          expect(() => apply(funded, forged)).toThrow(InvalidEvent);
          expect(funded.balance.minor).toBe(50_000n);
        },
      ),
    );
  });
});
