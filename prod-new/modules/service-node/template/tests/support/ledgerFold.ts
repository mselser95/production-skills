// TEST SUPPORT ONLY: a lenient pure fold over already-valid events (a repeated id is skipped, nothing
// is validated). It is not recovery: the strict, all-or-nothing rebuild is `recover` in src/domain/ledger.ts,
// and the architecture gate refuses any import of tests/ from src/ so production code cannot reach this.
import { apply, emptyState, Event, type State } from "../../src/domain/ledger.ts";
import type { Amount } from "../../src/domain/money.ts";

export function replay(events: Iterable<Event>): State {
  let state = emptyState();
  for (const event of events) {
    state = apply(state, event).state;
  }
  return state;
}

/** An Event that skipped the constructor (a stand-in for a corrupt or hand-built object): any `type`. */
export function forgedEvent(id: string, type: unknown, amount: Amount): Event {
  const forged: unknown = Object.create(Event.prototype, {
    id: { value: id },
    type: { value: type },
    amount: { value: amount },
  });
  if (!(forged instanceof Event)) {
    throw new TypeError("not an Event");
  }
  return forged;
}
