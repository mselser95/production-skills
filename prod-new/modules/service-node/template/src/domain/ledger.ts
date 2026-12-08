// The ledger decision function: apply(state, event) -> decision.
// Idempotent by event id: applying the same id twice has the economic effect once. The state is
// immutable; `version` counts events actually admitted (a duplicate does not bump it).
// Limitation, deliberate and shared with the other language templates: a duplicate is recognised
// by id alone, a repeated id carrying a different amount is treated as the same event.
import { DomainError, InvalidEvent, RecoveryError, ZeroAmount } from "./errors.ts";
import { Amount } from "./money.ts";

export const MAX_EVENT_ID_LENGTH = 128;

export const EventType = { Deposited: "deposited", Withdrawn: "withdrawn" } as const;
export type EventType = (typeof EventType)[keyof typeof EventType];

/** True only for exactly one of the EventType members: any other value, any other type, is not an event kind. */
export function isEventType(value: unknown): value is EventType {
  return value === EventType.Deposited || value === EventType.Withdrawn;
}

export const Outcome = { Applied: "applied", Duplicate: "duplicate" } as const;
export type Outcome = (typeof Outcome)[keyof typeof Outcome];

export class Event {
  readonly id: string;
  readonly type: EventType;
  readonly amount: Amount;

  constructor(id: string, type: EventType, amount: Amount) {
    if (typeof id !== "string" || id.length === 0 || id.length > MAX_EVENT_ID_LENGTH) {
      throw new InvalidEvent("an event id is 1 to 128 characters");
    }
    if (!isEventType(type)) {
      throw new InvalidEvent("an event type is deposited or withdrawn");
    }
    if (amount.minor === 0n) {
      throw new ZeroAmount("a zero amount is not an event");
    }
    this.id = id;
    this.type = type;
    this.amount = amount;
  }
}

export interface State {
  readonly balance: Amount;
  readonly applied: ReadonlySet<string>;
  readonly version: number;
}

export interface Decision {
  readonly state: State;
  readonly outcome: Outcome;
}

export function emptyState(): State {
  return { balance: new Amount(0n), applied: new Set<string>(), version: 0 };
}

/**
 * Fold one event into the state. Throws InvalidEvent for a type that is not an EventType member (an
 * object that bypassed the constructor), InsufficientFunds on an uncovered withdrawal and
 * AmountLimitExceeded on a deposit that would push the balance past the bound. Every kind is handled
 * explicitly: a new EventType member does not compile until the switch below handles it.
 */
export function apply(state: State, event: Event): Decision {
  if (!isEventType(event.type)) {
    throw new InvalidEvent("an event type is deposited or withdrawn");
  }
  if (state.applied.has(event.id)) {
    return { state, outcome: Outcome.Duplicate };
  }
  let balance: Amount;
  switch (event.type) {
    case EventType.Deposited:
      balance = state.balance.plus(event.amount);
      break;
    case EventType.Withdrawn:
      balance = state.balance.minus(event.amount);
      break;
    default: {
      const unhandled: never = event.type;
      throw new InvalidEvent(`unhandled event type ${String(unhandled)}`);
    }
  }
  const admitted: State = {
    balance,
    applied: new Set([...state.applied, event.id]),
    version: state.version + 1,
  };
  return { state: admitted, outcome: Outcome.Applied };
}

function validId(id: unknown): id is string {
  return typeof id === "string" && id.length > 0 && id.length <= MAX_EVENT_ID_LENGTH;
}

function field(entry: unknown, key: string): unknown {
  return typeof entry === "object" && entry !== null ? Reflect.get(entry, key) : undefined;
}

function wellFormed(entry: unknown): entry is Event {
  const type = field(entry, "type");
  const amount = field(entry, "amount");
  return (
    validId(field(entry, "id")) &&
    isEventType(type) &&
    amount instanceof Amount &&
    amount.minor > 0n
  );
}

/**
 * Rebuild the state from the journal on start. Only admitted events are ever journalled and the
 * applied-id set is unbounded, so EVERY entry must apply: the first one that is malformed, that the
 * rules refuse, or whose id was already folded is corruption. It throws RecoveryError naming the
 * entry index and its id (an id that is not a valid id is not echoed), never an amount, and no
 * partial state is returned.
 */
export function recover(journal: Iterable<unknown>): State {
  let state = emptyState();
  let index = 0;
  for (const entry of journal) {
    const id = field(entry, "id");
    const named = validId(id) ? ` (id ${JSON.stringify(id)})` : "";
    const refuse = (why: string, cause?: unknown): RecoveryError =>
      new RecoveryError(
        `journal is corrupt: entry ${String(index)}${named} ${why}; refusing to serve a partial ledger`,
        { cause },
      );
    if (!wellFormed(entry)) {
      throw refuse("is malformed");
    }
    let decision: Decision;
    try {
      decision = apply(state, entry);
    } catch (error) {
      if (error instanceof DomainError) {
        throw refuse(`is refused by the rules (${error.name})`, error);
      }
      throw error;
    }
    if (decision.outcome !== Outcome.Applied) {
      throw refuse("repeats an id already in the journal");
    }
    state = decision.state;
    index += 1;
  }
  return state;
}

/** Invariant: the balance equals deposits minus withdrawals of the distinct admitted events. */
export function conserved(state: State, events: Iterable<Event>): boolean {
  const seen = new Set<string>();
  let total = 0n;
  for (const event of events) {
    if (seen.has(event.id)) {
      continue;
    }
    seen.add(event.id);
    total += event.type === EventType.Deposited ? event.amount.minor : -event.amount.minor;
  }
  return (
    state.balance.minor === total &&
    seen.size === state.applied.size &&
    [...seen].every((id) => state.applied.has(id))
  );
}
