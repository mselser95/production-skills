// In-memory event log behind the EventStore port: process lifetime only.
import type { EventStore } from "../../app/ports.ts";
import type { Event } from "../../domain/ledger.ts";

export class MemoryStore implements EventStore {
  readonly #log: { event: Event; recordedAt: Date }[] = [];

  append(event: Event, recordedAt: Date): void {
    this.#log.push({ event, recordedAt });
  }

  load(): readonly Event[] {
    return this.#log.map((entry) => entry.event);
  }
}
