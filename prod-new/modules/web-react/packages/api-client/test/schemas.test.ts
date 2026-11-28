// provenance: candidate; ttl: 2027-06-30; subject: every exported schema is strict, money stays a decimal string, ids are safe integers and timestamps stay strings
import { describe, expect, it } from 'vitest';
import { z } from 'zod';
import * as barrel from '../src/schemas/index.ts';
import { AccountPageSchema, AccountSchema, pageOf } from '../src/schemas/index.ts';
import { DECIMAL_PATTERN, MAX_DECIMAL_LENGTH } from '../src/schemas/account.ts';
import { parseResponse } from '../src/index.ts';
import { GOOD_ACCOUNT, responseOf } from './helpers.ts';

/** Every object in a schema tree is strict (its catchall is `never`); returns the offending object paths. */
function looseObjects(schema: z.ZodType, path = '$'): string[] {
  if (schema instanceof z.ZodNullable || schema instanceof z.ZodOptional) return looseObjects(schema.unwrap() as z.ZodType, path);
  if (schema instanceof z.ZodArray) return looseObjects(schema.element as z.ZodType, `${path}[]`);
  if (schema instanceof z.ZodObject) {
    const own = schema._zod.def.catchall instanceof z.ZodNever ? [] : [path];
    return [...own, ...Object.entries(schema.shape as Record<string, z.ZodType>).flatMap(([k, s]) => looseObjects(s, `${path}.${k}`))];
  }
  return [];
}

const SCHEMAS: [string, z.ZodType][] = Object.entries(barrel).flatMap(([name, v]) => (v instanceof z.ZodType ? [[name, v] as [string, z.ZodType]] : []));

describe('strict schemas', () => {
  it('there are schemas to check (control), including the page envelope built from a helper', () => {
    expect(SCHEMAS.map(([n]) => n)).toEqual(expect.arrayContaining(['AccountSchema', 'AccountPageSchema']));
    expect(looseObjects(z.object({ a: z.string() }))).toEqual(['$']);
    expect(looseObjects(z.strictObject({ a: z.array(z.object({})) }))).toEqual(['$.a[]']);
  });
  it('every exported schema has no loose object anywhere in its tree', () => {
    for (const [name, s] of SCHEMAS) expect(looseObjects(s), name).toEqual([]);
    expect(looseObjects(pageOf(z.strictObject({ x: z.string() })))).toEqual([]);
  });
  it('an unknown key at the root or nested is refused', () => {
    expect(AccountSchema.safeParse({ ...(GOOD_ACCOUNT as object), extra: 1 }).success).toBe(false);
    const nested = { ...(GOOD_ACCOUNT as { balance: object }), balance: { ...(GOOD_ACCOUNT as { balance: object }).balance, extra: 1 } };
    expect(AccountSchema.safeParse(nested).success).toBe(false);
  });
});

describe('scalar rules', () => {
  const withField = (patch: object): boolean => AccountSchema.safeParse({ ...(GOOD_ACCOUNT as object), ...patch }).success;
  const withBalance = (patch: object): boolean => AccountSchema.safeParse({ ...(GOOD_ACCOUNT as { balance: object }), balance: { ...(GOOD_ACCOUNT as { balance: object }).balance, ...patch } }).success;
  it('a money amount is a decimal STRING: a number, an exponent, a comma, spaces and NaN text are refused', () => {
    for (const ok of ['0', '-0', '10.50', '1234567.8900', '-0.05', '123456789012345678901234567890.123456789']) expect(withBalance({ amount: ok }), ok).toBe(true);
    for (const bad of [10.5, 0, '1e5', '1,5', ' 1', '1 ', '+1', '.5', '5.', '01', 'NaN', 'Infinity', '', '0x10', '1.2.3', '١']) expect(withBalance({ amount: bad }), String(bad)).toBe(false);
  });
  it('the parsed amount is still the same string (no number conversion on the way)', () => {
    const r = AccountSchema.parse({ ...(GOOD_ACCOUNT as object), balance: { amount: '123456789012345678901234567890.123456789', currency: 'EUR' } });
    expect(r.balance.amount).toBe('123456789012345678901234567890.123456789');
  });
  it('a currency code is three upper-case letters', () => {
    for (const bad of ['eur', 'EU', 'EURO', 'E1R', '', 7]) expect(withBalance({ currency: bad }), String(bad)).toBe(false);
  });
  it('ids and counts are safe integers: no float, no string, nothing past 2^53 - 1, no zero or negative id', () => {
    for (const ok of [1, 7, Number.MAX_SAFE_INTEGER]) expect(withField({ id: ok }), String(ok)).toBe(true);
    for (const bad of [0, -1, 1.5, 2 ** 53, 2 ** 60, Number.NaN, Number.POSITIVE_INFINITY, '7', null]) expect(withField({ id: bad }), String(bad)).toBe(false);
    const page = (p: object): boolean => AccountPageSchema.safeParse({ items: [], page: { limit: 1, total: 0, nextCursor: null, ...p } }).success;
    expect(page({})).toBe(true);
    for (const bad of [{ limit: 0 }, { limit: 1.5 }, { total: -1 }, { total: 2 ** 53 }, { total: '3' }, { nextCursor: '' }, { nextCursor: 3 }]) expect(page(bad), JSON.stringify(bad)).toBe(false);
  });
  it('timestamps are ISO strings and stay strings; a date object, an epoch number and a loose date are refused', () => {
    expect(AccountSchema.parse(GOOD_ACCOUNT).updatedAt).toBe('2026-11-24T09:14:06.512Z');
    expect(withField({ updatedAt: '2026-11-23T17:02:44Z' })).toBe(true);
    for (const bad of [1790000000000, '2026-11-24', '24/11/2026', '2026-11-24 09:14:06', '2026-02-30T00:00:00Z', '2026-13-01T00:00:00Z', '2026-11-24T24:00:00Z', 'yesterday', '', null]) expect(withField({ updatedAt: bad }), String(bad)).toBe(false);
  });
  it('display names: 1 to 200 characters', () => {
    expect(withField({ displayName: '' })).toBe(false);
    expect(withField({ displayName: 'x'.repeat(201) })).toBe(false);
    expect(withField({ displayName: 'x'.repeat(200) })).toBe(true);
  });
});

describe('decimal seam with @ds-scope/format: the same grammar and the same length limit', () => {
  const amountOk = (amount: string): boolean => AccountSchema.safeParse({ ...(GOOD_ACCOUNT as { balance: object }), balance: { amount, currency: 'EUR' } }).success;
  it('the limit is 128 characters, a sign and a point counted: 128 passes, 129 is refused (format answers `too-long` at 129)', () => {
    expect(MAX_DECIMAL_LENGTH).toBe(128);
    expect(amountOk('1'.repeat(128))).toBe(true);
    expect(amountOk('1'.repeat(129))).toBe(false);
    expect(amountOk(`-${'1'.repeat(127)}`)).toBe(true);
    expect(amountOk(`-${'1'.repeat(128)}`)).toBe(false);
    expect(amountOk(`1.${'0'.repeat(126)}`)).toBe(true);
    expect(amountOk(`1.${'0'.repeat(127)}`)).toBe(false);
    expect(amountOk('1'.repeat(10_000))).toBe(false);
  });
  it('the grammar text is the one format parses (the repo selftest compares both files; this pins this side)', () => {
    expect(DECIMAL_PATTERN.source).toBe('^-?(0|[1-9][0-9]*)(\\.[0-9]+)?$');
  });
  it('a too-long amount is a `range` issue at the amount path and carries no value', async () => {
    const r = await parseResponse(AccountSchema, responseOf(200, { 'content-type': 'application/json' }, JSON.stringify({ ...(GOOD_ACCOUNT as object), balance: { amount: '7'.repeat(129), currency: 'EUR' } })), { endpoint: 'GET /a' });
    expect(r).toMatchObject({ ok: false, error: { kind: 'schema', issues: [{ path: '$.balance.amount', code: 'range' }] } });
    expect(JSON.stringify(r)).not.toContain('7777');
  });
});

describe('page cross-field checks: items never exceed limit, total is never below the items', () => {
  const acc = (id: number): object => ({ ...(GOOD_ACCOUNT as object), id });
  const page = (items: number, limit: number, total: number): object => ({ items: Array.from({ length: items }, (_, i) => acc(i + 1)), page: { limit, total, nextCursor: null } });
  const issuesOf = async (body: object): Promise<unknown> => {
    const r = await parseResponse(AccountPageSchema, responseOf(200, { 'content-type': 'application/json' }, JSON.stringify(body)), { endpoint: 'GET /a' });
    return r.ok ? 'ok' : r.error.kind === 'schema' ? r.error.issues : r.error.kind;
  };
  it('consistent pages pass: empty, full, partial, total beyond the page', async () => {
    for (const [i, l, t] of [[0, 1, 0], [2, 2, 2], [1, 5, 1], [2, 2, 40], [0, 10, 3]] as const) expect(await issuesOf(page(i, l, t)), `${i}/${l}/${t}`).toBe('ok');
  });
  it('more items than limit is an `other` issue at $.page.limit; a total below the items is one at $.page.total; both are reported; no value is carried', async () => {
    expect(await issuesOf(page(3, 2, 9))).toEqual([{ path: '$.page.limit', code: 'other' }]);
    expect(await issuesOf(page(3, 9, 2))).toEqual([{ path: '$.page.total', code: 'other' }]);
    expect(await issuesOf(page(3, 2, 2))).toEqual([{ path: '$.page.limit', code: 'other' }, { path: '$.page.total', code: 'other' }]);
  });
  it('a type error elsewhere is reported alone: the cross-field checks do not run over a malformed envelope', async () => {
    expect(await issuesOf({ items: [acc(1)], page: { limit: '1', total: 0, nextCursor: null } })).toEqual([{ path: '$.page.limit', code: 'type' }]);
  });
});
