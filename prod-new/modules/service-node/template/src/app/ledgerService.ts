// The ledger use-cases: deposit and withdraw, journaled before the state advances.
import { AmountLimitExceeded, InsufficientFunds, InvalidAmount } from "../domain/errors.ts";
import {
  apply,
  conserved,
  emptyState,
  Event,
  EventType,
  Outcome,
  recover,
  type State,
} from "../domain/ledger.ts";
import { Amount } from "../domain/money.ts";
import type { Clock, EventStore, IdGenerator, Recorder } from "./ports.ts";

export interface Receipt {
  readonly eventId: string;
  readonly outcome: Outcome;
  readonly balance: Amount;
}

/**
 * Single writer. `process` is synchronous from the read of the state to its replacement, and
 * Node runs it on one thread, so no interleaving is possible: that is the lock of this template.
 * A port that becomes asynchronous needs a real mutex here first.
 */
export class LedgerService {
  readonly #store: EventStore;
  readonly #clock: Clock;
  readonly #ids: IdGenerator;
  readonly #recorder: Recorder;
  #state: State = emptyState();

  constructor(store: EventStore, clock: Clock, ids: IdGenerator, recorder: Recorder) {
    this.#store = store;
    this.#clock = clock;
    this.#ids = ids;
    this.#recorder = recorder;
    this.#state = recover(store.load());
  }

  balance(): Amount {
    return this.#state.balance;
  }

  /** Check the conservation invariant of the live state against the log (O(n), on demand). */
  verify(): boolean {
    return conserved(this.#state, this.#store.load());
  }

  deposit(amount: string, eventId?: string): Receipt {
    return this.#recorder.span("svc.deposit", { event_type: EventType.Deposited }, () =>
      this.#process(EventType.Deposited, "deposit", amount, eventId),
    );
  }

  withdraw(amount: string, eventId?: string): Receipt {
    return this.#recorder.span("svc.withdraw", { event_type: EventType.Withdrawn }, () =>
      this.#process(EventType.Withdrawn, "withdraw", amount, eventId),
    );
  }

  #process(kind: EventType, command: string, amount: string, eventId?: string): Receipt {
    let event: Event;
    try {
      event = new Event(eventId ?? this.#ids.newId(), kind, Amount.parse(amount));
    } catch (error) {
      if (error instanceof InvalidAmount) {
        // unparseable, over the bound or zero: the client's input
        this.#recorder.counter("svc_commands_total", { command, outcome: "invalid_amount" });
      }
      throw error;
    }
    let decision;
    try {
      decision = apply(this.#state, event);
    } catch (error) {
      if (error instanceof InsufficientFunds || error instanceof AmountLimitExceeded) {
        this.#recorder.counter("svc_commands_total", { command, outcome: "rejected" });
      }
      throw error;
    }
    if (decision.outcome === Outcome.Applied) {
      // journal first: if append throws, the state is untouched
      this.#store.append(event, this.#clock.now());
      this.#state = decision.state;
    }
    this.#recorder.counter("svc_commands_total", { command, outcome: decision.outcome });
    this.#recorder.gauge("svc_ledger_balance_minor", this.#state.balance.minor);
    return { eventId: event.id, outcome: decision.outcome, balance: this.#state.balance };
  }
}
