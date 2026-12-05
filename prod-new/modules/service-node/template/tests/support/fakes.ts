// Test doubles: a fixed clock, a counting id generator, a recording Recorder, a failing store.
import type { Labels } from "../../src/app/ports.ts";
import type { Event } from "../../src/domain/ledger.ts";

export const fixedClock = { now: () => new Date("2026-01-01T00:00:00Z") };

export function counterIds(): { newId(): string } {
  let n = 0;
  return { newId: () => `id-${String((n += 1))}` };
}

export class RecordingRecorder {
  readonly counters: { name: string; labels: Labels }[] = [];
  readonly gauges: { name: string; value: number | bigint }[] = [];
  readonly spans: string[] = [];
  counter(name: string, labels: Labels = {}): void {
    this.counters.push({ name, labels });
  }
  gauge(name: string, value: number | bigint): void {
    this.gauges.push({ name, value });
  }
  span<T>(name: string, _attrs: Labels, fn: () => T): T {
    this.spans.push(name);
    return fn();
  }
}

export class FailingStore {
  append(): void {
    throw new Error("disk full");
  }
  load(): readonly Event[] {
    return [];
  }
}
