// provenance: candidate; ttl: 2027-06-30; subject: arbitrary JSON and arbitrary mutations of a good account never make parseResponse throw and are accepted exactly when an independent predicate accepts them
import fc from 'fast-check';
import { describe, expect, it } from 'vitest';
import { AccountSchema, parseResponse } from '../src/index.ts';
import { GOOD_ACCOUNT, responseOf } from './helpers.ts';
import type { Json } from './helpers.ts';

const SEED = 20261128;
const RUNS = 400;
const ctx = { endpoint: 'GET /p' };
const JSON_HEADERS = { 'content-type': 'application/json' };

const isRec = (v: unknown): v is Record<string, unknown> => typeof v === 'object' && v !== null && !Array.isArray(v);
const sameKeys = (v: Record<string, unknown>, keys: string[]): boolean => Object.keys(v).sort().join() === [...keys].sort().join();

/** A hand-written account predicate, independent of the schema library. */
function isAccount(v: unknown): boolean {
  if (!isRec(v) || !sameKeys(v, ['id', 'displayName', 'balance', 'updatedAt'])) return false;
  const { id, displayName, balance, updatedAt } = v;
  if (typeof id !== 'number' || !Number.isSafeInteger(id) || id < 1) return false;
  if (typeof displayName !== 'string' || displayName.length < 1 || displayName.length > 200) return false;
  if (!isRec(balance) || !sameKeys(balance, ['amount', 'currency'])) return false;
  if (typeof balance['amount'] !== 'string' || !/^-?(0|[1-9][0-9]*)(\.[0-9]+)?$/.test(balance['amount'])) return false;
  if (typeof balance['currency'] !== 'string' || !/^[A-Z]{3}$/.test(balance['currency'])) return false;
  if (typeof updatedAt !== 'string') return false;
  const m = /^(\d{4})-(\d{2})-(\d{2})T([01]\d|2[0-3]):[0-5]\d:[0-5]\d(\.\d+)?Z$/.exec(updatedAt);
  if (m === null) return false;
  const d = new Date(`${m[1]}-${m[2]}-${m[3]}T00:00:00Z`);
  return !Number.isNaN(d.getTime()) && d.toISOString().startsWith(`${m[1]}-${m[2]}-${m[3]}`);
}

const arbJson: fc.Arbitrary<Json> = fc.jsonValue() as fc.Arbitrary<Json>;
const field: fc.Arbitrary<Json> = fc.oneof(fc.constant(null), fc.integer(), fc.double({ noNaN: true, noDefaultInfinity: true }), fc.boolean(), fc.string(), fc.constantFrom('10.50', '-0', '1e5', 'EUR', 'eur', '2026-11-24T09:14:06Z', '2026-02-30T00:00:00Z', '2026-11-24T24:00:00Z', ''), fc.constantFrom(0, 1, 2 ** 53, 9007199254740991));
const arbAccount = fc.record({
  id: field,
  displayName: field,
  balance: fc.oneof(field, fc.record({ amount: field, currency: field }), fc.record({ amount: field, currency: field, extra: field })),
  updatedAt: field,
}, { requiredKeys: ['id', 'displayName', 'balance'] }) as fc.Arbitrary<Json>;
const arbGoodish = fc.record({
  id: fc.oneof(fc.integer({ min: 1, max: 9007199254740991 }), fc.integer({ min: -3, max: 0 })),
  displayName: fc.oneof(fc.string({ minLength: 1, maxLength: 200 }), fc.string({ minLength: 201, maxLength: 210 }), fc.constant('')),
  balance: fc.record({
    amount: fc.oneof(fc.stringMatching(/^-?(0|[1-9][0-9]{0,20})(\.[0-9]{1,12})?$/), fc.stringMatching(/^[0-9.e+ -]{0,12}$/)),
    currency: fc.oneof(fc.stringMatching(/^[A-Z]{3}$/), fc.stringMatching(/^[A-Za-z0-9]{0,4}$/)),
  }),
  updatedAt: fc.oneof(
    fc.tuple(fc.integer({ min: 1970, max: 2099 }), fc.integer({ min: 1, max: 13 }), fc.integer({ min: 1, max: 32 }), fc.integer({ min: 0, max: 24 }), fc.integer({ min: 0, max: 60 }), fc.integer({ min: 0, max: 60 }))
      .map(([y, mo, d, h, mi, s]) => `${y}-${`${mo}`.padStart(2, '0')}-${`${d}`.padStart(2, '0')}T${`${h}`.padStart(2, '0')}:${`${mi}`.padStart(2, '0')}:${`${s}`.padStart(2, '0')}Z`),
    fc.constant('2026-11-24T09:14:06.512Z'),
  ),
}) as fc.Arbitrary<Json>;

async function verdict(body: Json | string): Promise<boolean> {
  const r = await parseResponse(AccountSchema, responseOf(200, JSON_HEADERS, typeof body === 'string' ? body : JSON.stringify(body)), ctx);
  return r.ok;
}

describe('properties (fast-check, fixed seed)', () => {
  it('the predicate agrees with the known good and known bad account (control)', () => {
    expect(isAccount(GOOD_ACCOUNT)).toBe(true);
    expect(isAccount({ ...(GOOD_ACCOUNT as object), id: 0 })).toBe(false);
    expect(isAccount({ ...(GOOD_ACCOUNT as object), updatedAt: '2026-02-30T00:00:00Z' })).toBe(false);
  });
  it('1. arbitrary JSON never throws and is ok only when the predicate accepts it', async () => {
    await fc.assert(fc.asyncProperty(arbJson, async (v) => (await verdict(v)) === isAccount(v)), { seed: SEED, numRuns: RUNS });
  });
  it('2. arbitrary text as a body never throws and is ok only for JSON the predicate accepts', async () => {
    await fc.assert(fc.asyncProperty(fc.string(), async (text) => {
      let parsed: unknown = undefined;
      try { parsed = JSON.parse(text); } catch { parsed = undefined; }
      return (await verdict(text)) === isAccount(parsed);
    }), { seed: SEED, numRuns: RUNS });
  });
  it('3. account-shaped records with arbitrary field values: schema and predicate agree', async () => {
    await fc.assert(fc.asyncProperty(arbAccount, async (v) => (await verdict(v)) === isAccount(v)), { seed: SEED, numRuns: RUNS });
  });
  it('4. near-valid accounts (boundary ids, lengths, dates) agree, and the accepted ones are returned unchanged', async () => {
    let accepted = 0;
    await fc.assert(fc.asyncProperty(arbGoodish, async (v) => {
      const r = await parseResponse(AccountSchema, responseOf(200, JSON_HEADERS, JSON.stringify(v)), ctx);
      if (r.ok) { accepted++; if (JSON.stringify(r.value) !== JSON.stringify(v)) return false; }
      return r.ok === isAccount(v);
    }), { seed: SEED, numRuns: RUNS });
    expect(accepted).toBeGreaterThan(0);
  });
  it('5. any status, any headers and any body text: a typed result, never an exception; ok only for 2xx JSON that passes', async () => {
    await fc.assert(fc.asyncProperty(fc.integer({ min: -5, max: 700 }), fc.dictionary(fc.constantFrom('content-type', 'x-request-id', 'x-other'), fc.string()), fc.string(), async (status, headers, text) => {
      const r = await parseResponse(AccountSchema, responseOf(status, headers, text), ctx);
      if (!r.ok) return true;
      return status >= 200 && status < 300 && /json/i.test(headers['content-type'] ?? '') && isAccount(JSON.parse(text));
    }), { seed: SEED, numRuns: RUNS });
  });
  it('6. an error never contains any string value of the offending body', async () => {
    await fc.assert(fc.asyncProperty(arbAccount, fc.stringMatching(/^[a-z]{12,20}$/), async (v, secret) => {
      const body = { ...(v as object), displayName: secret, note: secret };
      const r = await parseResponse(AccountSchema, responseOf(200, JSON_HEADERS, JSON.stringify(body)), ctx);
      return r.ok || !JSON.stringify(r.error).includes(secret);
    }), { seed: SEED, numRuns: RUNS });
  });
});
