// Ports, declared where they are consumed and satisfied structurally by adapters and platform.
import type { Event } from "../domain/ledger.ts";

export interface Clock {
  /** The current time. */
  now(): Date;
}

export interface IdGenerator {
  /** A fresh unique event id. */
  newId(): string;
}

/** Append-only event log. */
export interface EventStore {
  append(event: Event, recordedAt: Date): void;
  /** Every appended event, in order. */
  load(): readonly Event[];
}

export type Labels = Readonly<Record<string, string>>;

/**
 * Where observability signals go. Every name must be declared in observability/*.yaml. Signal
 * names must be string literals and label keys literal object keys at the call site: the contract
 * test reads the source to compare them with the manifests.
 */
export interface Recorder {
  counter(name: string, labels?: Labels): void;
  gauge(name: string, value: number | bigint, labels?: Labels): void;
  span<T>(name: string, attrs: Labels, fn: () => T): T;
}
