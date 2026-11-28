import { existsSync, readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import type { ResponseLike } from '../src/index.ts';

// Shared test helpers (not a test file): fixture loading and a fake response. No network, no global mocking.

export type Json = string | number | boolean | null | Json[] | { [key: string]: Json };

export interface Fixture {
  readonly description: string;
  readonly request: { readonly method: string; readonly path: string };
  readonly status: number;
  readonly headers: Record<string, string>;
  readonly body?: Json;
  readonly bodyText?: string;
}

export const FIXTURE_DIR = fileURLToPath(new URL('../fixtures/', import.meta.url));

export function loadFixture(name: string): Fixture {
  if (!existsSync(FIXTURE_DIR + name)) throw new Error(`fixture ${name} does not exist in fixtures/: record or hand-write it (README, "Adding an endpoint", step 4), and check the file name in TARGETS / ENDPOINTS`);
  const raw: unknown = JSON.parse(readFileSync(FIXTURE_DIR + name, 'utf8'));
  if (typeof raw !== 'object' || raw === null || !('status' in raw) || !('headers' in raw) || !('request' in raw) || !('description' in raw)) throw new Error(`fixture ${name} has no status/headers/request/description`);
  return raw as Fixture;
}

export function bodyTextOf(f: Fixture): string {
  if (f.bodyText !== undefined) return f.bodyText;
  if (f.body === undefined) throw new Error('fixture has neither body nor bodyText');
  return JSON.stringify(f.body);
}

export function responseOf(status: number, headers: Record<string, string>, text: string | (() => Promise<string>)): ResponseLike {
  const lower = new Map(Object.entries(headers).map(([k, v]) => [k.toLowerCase(), v]));
  return {
    status,
    headers: { get: (name: string) => lower.get(name.toLowerCase()) ?? null },
    text: typeof text === 'string' ? () => Promise.resolve(text) : text,
  };
}

export function responseOfFixture(f: Fixture, over: { status?: number; headers?: Record<string, string>; text?: string } = {}): ResponseLike {
  return responseOf(over.status ?? f.status, over.headers ?? f.headers, over.text ?? bodyTextOf(f));
}

export function jsonResponse(value: Json, requestId = 'req-test-1'): ResponseLike {
  return responseOf(200, { 'content-type': 'application/json', 'x-request-id': requestId }, JSON.stringify(value));
}

export const GOOD_ACCOUNT: Json = {
  id: 7,
  displayName: 'Main',
  balance: { amount: '10.50', currency: 'EUR' },
  updatedAt: '2026-11-24T09:14:06.512Z',
};
