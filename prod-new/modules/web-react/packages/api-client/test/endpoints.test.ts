// provenance: candidate; ttl: 2027-06-30; subject: what each exported ENDPOINT FUNCTION does with a response, run against a fake fetch (it never reads the source, so a relaxed schema fails here however it was spelled)
import { describe, expect, it } from 'vitest';
import type { z } from 'zod';
import * as pkg from '../src/index.ts';
import type { Account, AccountPage, ClientConfig, PageOf, ParseResult } from '../src/index.ts';
import { loadFixture, responseOf } from './helpers.ts';
import type { Fixture, Json } from './helpers.ts';
import { closedValues, schemaAt } from './schema-walk.ts';
import { flipVariants, gram, isObj, nodes, removedVariants, schemaErrorProblem, unknownKeyVariants } from './support/variants.ts';

// THE ENDPOINT TEST. test/guard.test.ts reads the source and test/schema-walk.test.ts and test/replay.test.ts check SCHEMAS,
// but nothing there looks at what an endpoint FUNCTION does with a response: a schema relaxed through a spelling no text rule
// knows (a re-export, a wrapper, an alias) passes all of them. This file calls the function against a fake `fetch` and
// compares the result with the good fixture and with every bad variant of it, so it does not depend on how the source reads.
//
// To add an endpoint: one row of ENDPOINTS below (README, "Adding an endpoint", step 8).
//
// WHAT IS AN ENDPOINT: every function exported (as a value) from src/index.ts, EXCEPT the names of NOT_ENDPOINTS. A new exported
// function is therefore an endpoint by default: it needs a row, or an entry in NOT_ENDPOINTS with the reason it is not one.
export const NOT_ENDPOINTS: ReadonlyMap<string, string> = new Map([
  ['describeError', 'maps an error to a view name; calls nothing'],
  ['parseResponse', 'the one reader of a body: takes a schema and a response, not a request'],
  ['parseNoContent', 'the no-content twin of parseResponse'],
  ['request', 'the typed wrapper around fetch: takes a spec, not an endpoint'],
  ['buildUrl', 'builds a URL from a base and parts; sends nothing'],
  ['parseBase', 'validates a base URL; sends nothing'],
  ['urlProblem', 'checks a built URL; sends nothing'],
  ['pageOf', 'a schema factory (the envelope of a list); it only builds a schema'],
]);

const BASE = 'https://api.example.test';

export interface Row {
  /** The exported function, by name: the test looks it up in src/index.ts and calls THAT one. */
  readonly name: string;
  /** Example arguments, `config` first. */
  readonly args: (config: ClientConfig) => unknown[];
  /** The good fixture that answers it (a file in fixtures/; its status, headers and body are served). */
  readonly fixture: string;
  /** What the function must send: method, exact URL and the exact request body text (none for a body-less request). */
  readonly method: string;
  readonly url: string;
  readonly body?: string;
  /** The schema the answer is checked against, ONLY to choose the flips of an enum or a literal; it never decides a verdict. */
  readonly schema?: z.ZodType;
  /** Nullable paths of the body, in the path grammar of ALLOWED in test/schema-walk.test.ts (`[]` is every array element). */
  readonly nullable?: readonly string[];
  /** The endpoint returns no content: its good answer is an empty 204 / 205 and `ok: true` with `undefined`. */
  readonly noContent?: true;
}

export const ENDPOINTS: readonly Row[] = [
  { name: 'getAccount', args: (c) => [c, 7], fixture: 'account-get.200.json', method: 'GET', url: `${BASE}/accounts/7`, schema: pkg.AccountSchema },
  { name: 'listAccounts', args: (c) => [c, { limit: 25 }], fixture: 'accounts-list.200.json', method: 'GET', url: `${BASE}/accounts?limit=25`, schema: pkg.AccountPageSchema, nullable: ['$.page.nextCursor'] },
  { name: 'listAccounts', args: (c) => [c, { limit: 25, cursor: 'abc' }], fixture: 'accounts-list-last.200.json', method: 'GET', url: `${BASE}/accounts?limit=25&cursor=abc`, schema: pkg.AccountPageSchema, nullable: ['$.page.nextCursor'] },
  { name: 'renameAccount', args: (c) => [c, 7, 'Main'], fixture: 'account-get.200.json', method: 'PATCH', url: `${BASE}/accounts/7`, body: '{"displayName":"Main"}', schema: pkg.AccountSchema },
  { name: 'deleteAccount', args: (c) => [c, 7], fixture: 'account-delete.204.json', method: 'DELETE', url: `${BASE}/accounts/7`, noContent: true },
  { name: 'deleteAccount', args: (c) => [c, 7], fixture: 'account-delete.205.json', method: 'DELETE', url: `${BASE}/accounts/7`, noContent: true },
];

/** The exported endpoint functions with no row, and the rows and list entries that name something that is not what they claim. `[]` when all is well. */
export function coverageProblems(exported: Readonly<Record<string, unknown>>, rows: readonly Row[], notEndpoints: ReadonlyMap<string, string>): string[] {
  const out: string[] = [];
  const how = 'add one row to ENDPOINTS in test/endpoints.test.ts (README, "Adding an endpoint", step 8), or, if it is not an endpoint, an entry with the reason to NOT_ENDPOINTS';
  const fnNames = Object.entries(exported).filter(([, v]) => typeof v === 'function').map(([k]) => k);
  for (const name of fnNames) if (!notEndpoints.has(name) && !rows.some((r) => r.name === name)) out.push(`${name}: an exported function of src/index.ts and no row of ENDPOINTS: ${how}`);
  for (const r of rows) if (!fnNames.includes(r.name)) out.push(`${r.name}: a row of ENDPOINTS names no function exported from src/index.ts`);
  for (const [name, reason] of notEndpoints) {
    if (!fnNames.includes(name)) out.push(`${name}: listed in NOT_ENDPOINTS but not an exported function (stale entry)`);
    if (reason.trim() === '') out.push(`${name}: NOT_ENDPOINTS needs a reason`);
    if (rows.some((r) => r.name === name)) out.push(`${name}: both a row of ENDPOINTS and an entry of NOT_ENDPOINTS`);
  }
  return out;
}

interface Sent { readonly url: string; readonly method: string; readonly body: string | undefined }
type Failed = Extract<ParseResult<unknown>, { ok: false }>;
const isResult = (v: unknown): v is ParseResult<unknown> => typeof v === 'object' && v !== null && 'ok' in v && typeof v.ok === 'boolean';

/** Call the named exported function with a fake fetch that serves `status` / `headers` / `text`; what it sent is recorded. */
async function callRow(row: Row, status: number, headers: Record<string, string>, text: string): Promise<{ result: ParseResult<unknown>; sent: Sent[] }> {
  const sent: Sent[] = [];
  const config: ClientConfig = {
    baseUrl: BASE,
    credentials: 'omit',
    headers: {},
    timeoutMs: 5000,
    fetch: (url, init) => {
      sent.push({ url, method: init.method, body: init.body });
      return Promise.resolve(responseOf(status, headers, text));
    },
  };
  const fn: unknown = Reflect.get(pkg, row.name);
  if (typeof fn !== 'function') throw new Error(`${row.name} is not an exported function`);
  const result: unknown = await Reflect.apply(fn, undefined, row.args(config));
  if (!isResult(result)) throw new Error(`${row.name} did not return a result`);
  return { result, sent };
}

const verdict = (r: ParseResult<unknown>): { ok: true } | { ok: false; error: Failed['error'] } => (r.ok ? { ok: true } : { ok: false, error: r.error });
const labelOf = (row: Row): string => `${row.name} <- ${row.fixture}`;
const bodyOf = (f: Fixture, row: Row): Json => {
  if (f.body === undefined) throw new Error(`${row.fixture} has no body`);
  return f.body;
};
const jsonRows = ENDPOINTS.filter((r) => r.noContent !== true);
const emptyRows = ENDPOINTS.filter((r) => r.noContent === true);

describe('endpoints: every exported endpoint function has a row (a new one is an endpoint by default)', () => {
  it('control: the exported surface is read from src/index.ts and holds functions and non-functions', () => {
    const fns = Object.entries(pkg).filter(([, v]) => typeof v === 'function').map(([k]) => k);
    expect(fns).toContain('getAccount');
    expect(fns).toContain('request');
    expect(typeof pkg.MAX_TIMEOUT_MS).toBe('number');
  });
  it('every exported function is a row of ENDPOINTS or an entry of NOT_ENDPOINTS, and every row and entry names a real function', () => {
    expect(coverageProblems(pkg, ENDPOINTS, NOT_ENDPOINTS)).toEqual([]);
  });
  it('control: a new exported function with no row is named, with the step to follow; a row or entry for nothing is named too', () => {
    const withNew = { ...pkg, controlNewEndpoint: () => Promise.resolve({ ok: true }) };
    const problems = coverageProblems(withNew, ENDPOINTS, NOT_ENDPOINTS);
    expect(problems).toHaveLength(1);
    expect(problems[0]).toContain('controlNewEndpoint');
    expect(problems[0]).toContain('step 8');
    expect(coverageProblems(withNew, [...ENDPOINTS, { name: 'controlNewEndpoint', args: (c) => [c], fixture: 'account-get.200.json', method: 'GET', url: BASE }], NOT_ENDPOINTS), 'a row clears it').toEqual([]);
    expect(coverageProblems(withNew, ENDPOINTS, new Map([...NOT_ENDPOINTS, ['controlNewEndpoint', 'sends nothing']])), 'a listed reason clears it').toEqual([]);
    expect(coverageProblems(pkg, [...ENDPOINTS, { name: 'getNothing', args: (c) => [c], fixture: 'account-get.200.json', method: 'GET', url: BASE }], NOT_ENDPOINTS).join('\n')).toContain('getNothing');
    expect(coverageProblems(pkg, ENDPOINTS, new Map([...NOT_ENDPOINTS, ['gone', 'was removed']])).join('\n')).toContain('stale entry');
    expect(coverageProblems(pkg, ENDPOINTS, new Map([...NOT_ENDPOINTS, ['getAccount', 'wrongly listed']])).join('\n')).toContain('both a row');
  });
  it('the four shipped endpoint functions each have a row (control; a new endpoint adds rows, it never edits this)', () => {
    const names = ENDPOINTS.map((r) => r.name);
    for (const n of ['deleteAccount', 'getAccount', 'listAccounts', 'renameAccount']) expect(names, n).toContain(n);
  });
  it('PageOf<Account> is the type of the page schema output (a list endpoint is typed with it)', () => {
    const mutual = (a: AccountPage, b: PageOf<Account>): [PageOf<Account>, AccountPage] => [a, b];
    expect(mutual({ items: [], page: { limit: 1, total: 0, nextCursor: null } }, { items: [], page: { limit: 1, total: 0, nextCursor: null } })).toHaveLength(2);
  });
});

describe('endpoints: the good answer comes back unchanged, and the request is the one the row says', () => {
  it('each row: ok, a value that DEEP-EQUALS the fixture body (nothing dropped, added or rewritten), and the method / URL / body sent', async () => {
    for (const row of jsonRows) {
      const f = loadFixture(row.fixture);
      const { result, sent } = await callRow(row, f.status, f.headers, JSON.stringify(f.body));
      expect(result.ok, labelOf(row)).toBe(true);
      if (!result.ok) continue;
      expect(result.value, labelOf(row)).toStrictEqual(f.body);
      expect(JSON.stringify(result.value), `${labelOf(row)}: key order`).toBe(JSON.stringify(f.body));
      expect(sent, labelOf(row)).toEqual([{ url: row.url, method: row.method, body: row.body }]);
    }
  });
  it('each no-content row: ok with an undefined value for the recorded empty answer, and the request it says', async () => {
    expect(emptyRows.length, 'a no-content row with a 204 and one with a 205').toBeGreaterThanOrEqual(2);
    for (const row of emptyRows) {
      const f = loadFixture(row.fixture);
      expect([204, 205], labelOf(row)).toContain(f.status);
      const { result, sent } = await callRow(row, f.status, f.headers, '');
      expect(result, labelOf(row)).toEqual({ ok: true, value: undefined });
      expect(sent, labelOf(row)).toEqual([{ url: row.url, method: row.method, body: row.body }]);
    }
  });
});

describe('endpoints: every bad variant of the good body is a typed error from the function itself', () => {
  async function run(row: Row, body: Json): Promise<{ ok: true } | { ok: false; error: Failed['error'] }> {
    const f = loadFixture(row.fixture);
    return verdict((await callRow(row, f.status, f.headers, JSON.stringify(body))).result);
  }
  const closedAt = (row: Row) => (path: readonly (string | number)[]): 'enum' | 'literal' | null => (row.schema === undefined ? null : (closedValues(schemaAt(row.schema, path))?.kind ?? null));

  it('an unknown key at every object level (the top level, every nested object, every object in an array) is a schema error at that object', async () => {
    for (const row of jsonRows) {
      const body = bodyOf(loadFixture(row.fixture), row);
      const variants = unknownKeyVariants(body);
      expect(variants.length, `${labelOf(row)}: one per object`).toBe(nodes(body).filter((n) => isObj(n.value)).length);
      for (const v of variants) {
        const label = `${labelOf(row)} extra key at ${v.at}`;
        expect(schemaErrorProblem(await run(row, v.body), v.at, 'unknown-key', label, v.body), label).toBeNull();
      }
    }
  });
  it('each field removed, in turn, is a schema error at that field', async () => {
    for (const row of jsonRows) {
      const body = bodyOf(loadFixture(row.fixture), row);
      const variants = removedVariants(body);
      expect(variants.length, `${labelOf(row)}: one per object field`).toBe(nodes(body).filter((n) => typeof n.path[n.path.length - 1] === 'string').length);
      for (const v of variants) {
        const label = `${labelOf(row)} remove ${v.at}`;
        expect(schemaErrorProblem(await run(row, v.body), v.at, 'type', label, v.body), label).toBeNull();
      }
    }
  });
  it('each leaf (and node) type-flipped is a schema error at that node; a null on a listed nullable is the one accepted flip', async () => {
    for (const row of jsonRows) {
      const body = bodyOf(loadFixture(row.fixture), row);
      const variants = flipVariants(body, closedAt(row));
      expect(variants.length, `${labelOf(row)}: at least two flips per node`).toBeGreaterThanOrEqual(2 * nodes(body).length);
      for (const v of variants) {
        const label = `${labelOf(row)} flip ${v.at} -> ${JSON.stringify(v.flip)}`;
        const res = await run(row, v.body);
        if (v.flip === null && (row.nullable ?? []).includes(gram(v.path))) { expect(res.ok, label).toBe(true); continue; }
        expect(schemaErrorProblem(res, v.at, 'type', label, v.body), label).toBeNull();
      }
    }
  });
  it('a wrong content type, a cut body and a non-2xx status are body / http errors from the function (the good body is never returned)', async () => {
    for (const row of jsonRows) {
      const f = loadFixture(row.fixture);
      const text = JSON.stringify(f.body);
      const html = await callRow(row, f.status, { ...f.headers, 'content-type': 'text/html' }, text);
      expect(html.result, labelOf(row)).toMatchObject({ ok: false, error: { kind: 'body', reason: 'content-type' } });
      const cut = await callRow(row, f.status, f.headers, text.slice(0, Math.floor(text.length / 2)));
      expect(cut.result, labelOf(row)).toMatchObject({ ok: false, error: { kind: 'body', reason: 'invalid-json' } });
      for (const status of [404, 500]) expect((await callRow(row, status, f.headers, text)).result, `${labelOf(row)} ${status}`).toMatchObject({ ok: false, error: { kind: 'http', status } });
    }
  });
  it('a no-content endpoint: a body on the 204 / 205, a 200 with or without a body, and any other 2xx are a body error unexpected-body', async () => {
    for (const row of emptyRows) {
      const f = loadFixture(row.fixture);
      for (const text of ['{}', 'null', 'x', ' ']) {
        const r = await callRow(row, f.status, f.headers, text);
        expect(r.result, `${labelOf(row)} body ${JSON.stringify(text)}`).toMatchObject({ ok: false, error: { kind: 'body', reason: 'unexpected-body' } });
      }
      for (const status of [200, 201, 202]) {
        for (const text of ['', '{"deleted":true}']) expect((await callRow(row, status, f.headers, text)).result, `${labelOf(row)} ${status} ${JSON.stringify(text)}`).toMatchObject({ ok: false, error: { kind: 'body', reason: 'unexpected-body' } });
      }
      expect((await callRow(row, 404, f.headers, '')).result, labelOf(row)).toMatchObject({ ok: false, error: { kind: 'http', status: 404 } });
    }
  });
});
