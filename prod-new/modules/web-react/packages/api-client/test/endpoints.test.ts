// provenance: candidate; ttl: 2027-06-30; subject: what each exported ENDPOINT FUNCTION does with a response, run against a fake fetch (proof on every path its schema's fixtures show; the schema walk and the shape rule cover what no fixture shows)
import { readFileSync } from 'node:fs';
import { describe, expect, it, vi } from 'vitest';
import { z } from 'zod';
import * as pkg from '../src/index.ts';
import type { Account, AccountPage, CallOptions, ClientConfig, PageOf, ParseResult } from '../src/index.ts';
import { loadFixture, responseOf } from './helpers.ts';
import type { Json } from './helpers.ts';
import { closedValues, schemaAt } from './schema-walk.ts';
import { TARGETS, showsProblems } from './support/targets.ts';
import { flipVariants, fmt, gram, isObj, nodes, removedVariants, replaceAt, schemaErrorProblem, unknownKeyVariants } from './support/variants.ts';

// The specs handed to `request`, seen at the boundary every endpoint crosses (the real `request` still runs).
const seen = vi.hoisted(() => ({ specs: [] as Record<string, unknown>[] }));
vi.mock('../src/request.ts', async (importOriginal) => {
  const real = await importOriginal<typeof import('../src/request.ts')>();
  const spy = (config: unknown, spec: Record<string, unknown>): unknown => {
    seen.specs.push(spec);
    return Reflect.apply(real.request, undefined, [config, spec]);
  };
  return { ...real, request: spy };
});

// THE ENDPOINT TEST. It is one of THREE layers, and each sees what the others cannot:
//   1. the SHAPE RULE (`endpoint-shape` in test/guard.test.ts) reads the source: an endpoint is `return request(...)` and nothing
//      else, so nothing can happen to a response after `request` returns, on ANY path. It cannot see what the arguments say
//      (a schema, a route): that is layer 2.
//   2. THIS FILE runs each endpoint function against a fake `fetch` and proves its behaviour on every path the fixtures of ITS
//      schema show: the good body comes back `toStrictEqual`, each generated bad variant is the right typed error, the error
//      table (network, abort, 401, 403, 404, 429, 500, a wrong content type, a cut body, a wrong 2xx) is typed. It cannot see a
//      relaxation on a path NO fixture shows: that is layer 3.
//   3. the SCHEMA WALK and the replay (test/schema-walk.test.ts, test/replay.test.ts) read each schema: every path of a schema is
//      shown by a fixture and every form is on the allow-list. They do not run an endpoint.
// A row is bound to its schema (it names a TARGETS schema and one of that target's fixtures, and the spec `request` receives
// carries that very schema object), so an endpoint is never tested against a poorer fixture than its schema's target has.
//
// To add an endpoint: one row of ENDPOINTS below (README, "Adding an endpoint", step 8).
//
// WHAT IS AN ENDPOINT: every function exported from src/index.ts, EXCEPT the names of NOT_ENDPOINTS. src/index.ts exports only
// functions, types and the pinned values below: an exported object or class, or a function with properties, is red, so
// nothing callable hides inside a value.

/** The values (not functions) src/index.ts may export. PINNED: a new one is a visible diff here. */
export const PINNED_VALUES: readonly string[] = ['AccountPageSchema', 'AccountSchema', 'MAX_TIMEOUT_MS'];

/** The exports of src/index.ts that are not endpoints, PINNED by name in two places: here and `PINNED_NOT_ENDPOINTS`. */
export interface NotEndpoint {
  readonly reason: string;
  /** Trivially valid example arguments: the function is called with them and must never call fetch. */
  readonly args: (config: ClientConfig) => unknown[];
  /** `request` and `parseResponse` only: not called (one is the wrapper around fetch, the other reads a response it is handed). */
  readonly exempt?: string;
}
const OK_RESPONSE = (): ReturnType<typeof responseOf> => responseOf(204, {}, '');
export const NOT_ENDPOINTS: ReadonlyMap<string, NotEndpoint> = new Map<string, NotEndpoint>([
  ['describeError', { reason: 'maps an error to a view name; calls nothing', args: () => [{ kind: 'network', endpoint: 'GET /x', reason: 'failed' }] }],
  ['parseResponse', { reason: 'the one reader of a body: takes a schema and a response, not a request', args: () => [], exempt: 'takes a response it is handed; it never fetches' }],
  ['parseNoContent', { reason: 'the no-content twin of parseResponse', args: () => [OK_RESPONSE(), { endpoint: 'DELETE /x' }] }],
  ['request', { reason: 'the typed wrapper around fetch: takes a spec, not an endpoint', args: () => [], exempt: 'the one wrapper that calls fetch, by design' }],
  ['buildUrl', { reason: 'builds a URL from a base and parts; sends nothing', args: () => ['https://api.example.test', '/accounts/{accountId}', { accountId: 7 }, {}] }],
  ['parseBase', { reason: 'validates a base URL; sends nothing', args: () => ['https://api.example.test'] }],
  ['urlProblem', { reason: 'checks a built URL; sends nothing', args: () => [pkg.parseBase('https://api.example.test'), 'https://api.example.test/accounts/7', ['accounts', '7'], 0] }],
  ['pageOf', { reason: 'a schema factory (the envelope of a list); it only builds a schema', args: () => [z.string()] }],
]);
/** The same names, as a sorted literal: adding an entry to NOT_ENDPOINTS is a diff in two places. */
export const PINNED_NOT_ENDPOINTS: readonly string[] = ['buildUrl', 'describeError', 'pageOf', 'parseBase', 'parseNoContent', 'parseResponse', 'request', 'urlProblem'];
export const PINNED_EXEMPT: readonly string[] = ['parseResponse', 'request'];

const BASE = 'https://api.example.test';

interface RowBase {
  /** The exported function, by name: the test looks it up in src/index.ts and calls THAT one. */
  readonly name: string;
  /** Example arguments, `config` first and the function's `options` (the abort signal) last. */
  readonly args: (config: ClientConfig, options: CallOptions) => unknown[];
  /** The good fixture that answers it (a file in fixtures/; its status, headers and body are served). */
  readonly fixture: string;
  /** What the function must send: method, exact URL and the exact request body text (none for a body-less request). The fixture's recorded request must say the same (method and path). */
  readonly method: string;
  readonly url: string;
  readonly body?: string;
}
/** A JSON endpoint names its schema: a `TARGETS` schema of test/support/targets.ts, and `fixture` is one of that target's fixtures. */
export interface JsonRow extends RowBase {
  readonly schema: z.ZodType;
  /** Nullable paths of the body, in the path grammar of ALLOWED in test/schema-walk.test.ts (`[]` is every array element). */
  readonly nullable?: readonly string[];
  readonly noContent?: undefined;
}
/** The endpoint returns no content: its good answer is an empty 204 / 205 and `ok: true` with `undefined`. */
export interface EmptyRow extends RowBase {
  readonly noContent: true;
  readonly schema?: undefined;
}
export type Row = JsonRow | EmptyRow;

export const ENDPOINTS: readonly Row[] = [
  { name: 'getAccount', args: (c, o) => [c, 4821, o], fixture: 'account-get.200.json', method: 'GET', url: `${BASE}/accounts/4821`, schema: pkg.AccountSchema },
  { name: 'listAccounts', args: (c, o) => [c, { limit: 2 }, o], fixture: 'accounts-list.200.json', method: 'GET', url: `${BASE}/accounts?limit=2`, schema: pkg.AccountPageSchema, nullable: ['$.page.nextCursor'] },
  { name: 'listAccounts', args: (c, o) => [c, { limit: 2, cursor: 'eyJhZnRlciI6NDgyNH0' }, o], fixture: 'accounts-list-last.200.json', method: 'GET', url: `${BASE}/accounts?limit=2&cursor=eyJhZnRlciI6NDgyNH0`, schema: pkg.AccountPageSchema, nullable: ['$.page.nextCursor'] },
  { name: 'renameAccount', args: (c, o) => [c, 4821, 'Main', o], fixture: 'account-rename.200.json', method: 'PATCH', url: `${BASE}/accounts/4821`, body: '{"displayName":"Main"}', schema: pkg.AccountSchema },
  { name: 'deleteAccount', args: (c, o) => [c, 42, o], fixture: 'account-delete.204.json', method: 'DELETE', url: `${BASE}/accounts/42`, noContent: true },
  { name: 'deleteAccount', args: (c, o) => [c, 43, o], fixture: 'account-delete.205.json', method: 'DELETE', url: `${BASE}/accounts/43`, noContent: true },
];

/** The text every string leaf is tried with: leading and trailing spaces, mixed case and a non-ASCII character (what a trim, a case fold or an ASCII-only rewrite would change). */
export const MARKER = '  Mixed-Case Ünï  ';
/**
 * The ladder of markers, from long to short: a string with a `.max()` under the marker's length is tried with the next one down.
 * Every rung keeps an edge space and a non-ASCII or mixed-case character, so a trim or a case fold still changes it.
 */
export const MARKERS: readonly string[] = [MARKER, ' Mixed-Case Ü ', ' Mixed Ü ', ' Ünï ', ' Ü ', ' Ü'];
export interface Probed { readonly body: Json; readonly replaced: number; readonly substituted: readonly string[]; readonly skipped: readonly string[] }
/**
 * The good body with every STRING leaf the schema accepts an arbitrary string at replaced by a MARKER (the first rung of the ladder
 * the schema accepts), and every NUMBER leaf by a distinctive in-range value (the usual candidates first; then, for a bounded
 * integer, the nearest accepted values found by galloping up and down from the served one), found by TRYING each against the
 * schema (a leaf the schema refuses every candidate at, a decimal, a currency code, a timestamp, an enum member, a count tied to
 * another field, keeps its served value). It does not depend on what a fixture shows: a function that trims, folds case, rounds
 * or defaults a value changes it. Returns the body, how many leaves were replaced, and which leaves were substituted and which skipped.
 */
export function passThroughBody(schema: z.ZodType, body: Json): Probed {
  let cur = body;
  const substituted: string[] = [];
  const skipped: string[] = [];
  for (const n of nodes(body)) {
    if (n.path.length === 0) continue;
    const accepts = (c: Json): boolean => schema.safeParse(replaceAt(cur, n.path, () => c)).success;
    let chosen: Json | undefined;
    if (typeof n.value === 'string') chosen = MARKERS.find(accepts);
    else if (typeof n.value === 'number') {
      const v = n.value;
      chosen = [v + 77, v + 1013, 31337, 123457].find((c) => accepts(c));
      if (chosen === undefined && Number.isSafeInteger(v)) {
        for (const dir of [1, -1]) {
          let best = v;
          for (let step = 1; step <= 2 ** 30; step *= 2) { if (accepts(v + dir * step)) best = v + dir * step; else break; }
          if (best !== v) { chosen = best; break; }
        }
      }
    } else continue;
    if (chosen === undefined) { skipped.push(fmt(n.path)); continue; }
    cur = replaceAt(cur, n.path, () => chosen);
    substituted.push(fmt(n.path));
  }
  return { body: cur, replaced: substituted.length, substituted, skipped };
}

const isFn = (v: unknown): v is (...a: unknown[]) => unknown => typeof v === 'function';
const isClass = (v: unknown): boolean => isFn(v) && /^class[\s{]/.test(Function.prototype.toString.call(v));

/** What src/index.ts exports that is neither a function nor a pinned value, a class, or a function that carries properties. `[]` when all is well. */
export function exportProblems(exported: Readonly<Record<string, unknown>>, pinned: readonly string[]): string[] {
  const out: string[] = [];
  const how = 'src/index.ts exports functions, types and the pinned values of PINNED_VALUES in test/endpoints.test.ts only: put it behind a function, or pin it there with a reason';
  for (const [name, v] of Object.entries(exported)) {
    if (isClass(v)) out.push(`${name}: a class exported from src/index.ts: ${how}`);
    else if (isFn(v)) { if (Object.keys(v).length > 0) out.push(`${name}: a function with properties (${Object.keys(v).join(', ')}): ${how}`); }
    else if (!pinned.includes(name)) out.push(`${name}: a ${typeof v === 'object' ? 'object' : typeof v} value exported from src/index.ts and not pinned: ${how}`);
  }
  for (const name of pinned) if (!(name in exported) || isFn(exported[name])) out.push(`${name}: pinned in PINNED_VALUES but not an exported value (stale entry)`);
  return out;
}

/** The exported endpoint functions with no row, and the rows and list entries that name something that is not what they claim. `[]` when all is well. */
export function coverageProblems(exported: Readonly<Record<string, unknown>>, rows: readonly Row[], notEndpoints: ReadonlyMap<string, NotEndpoint>): string[] {
  const out: string[] = [];
  const how = 'add one row to ENDPOINTS in test/endpoints.test.ts (README, "Adding an endpoint", step 8), or, if it is not an endpoint, a pinned entry with the reason and example args to NOT_ENDPOINTS and PINNED_NOT_ENDPOINTS';
  const fnNames = Object.entries(exported).filter(([, v]) => isFn(v)).map(([k]) => k);
  for (const name of fnNames) if (!notEndpoints.has(name) && !rows.some((r) => r.name === name)) out.push(`${name}: an exported function of src/index.ts and no row of ENDPOINTS: ${how}`);
  for (const r of rows) if (!fnNames.includes(r.name)) out.push(`${r.name}: a row of ENDPOINTS names no function exported from src/index.ts`);
  for (const [name, e] of notEndpoints) {
    if (!fnNames.includes(name)) out.push(`${name}: listed in NOT_ENDPOINTS but not an exported function (stale entry)`);
    if (e.reason.trim() === '') out.push(`${name}: NOT_ENDPOINTS needs a reason`);
    if (rows.some((r) => r.name === name)) out.push(`${name}: both a row of ENDPOINTS and an entry of NOT_ENDPOINTS`);
  }
  return out;
}

/** Every entry that is not exempt is CALLED with its example args and a fetch spy installed where endpoints get theirs (config.fetch) and on globalThis: it must never fetch. */
export async function notEndpointProblems(exported: Readonly<Record<string, unknown>>, entries: ReadonlyMap<string, NotEndpoint>): Promise<string[]> {
  const out: string[] = [];
  const calls: string[] = [];
  const config: ClientConfig = { baseUrl: BASE, credentials: 'omit', headers: {}, timeoutMs: 1000, fetch: (url) => { calls.push(url); return Promise.reject(new Error('no fetch here')); } };
  const realFetch = globalThis.fetch;
  globalThis.fetch = ((url: unknown) => { calls.push(String(url)); return Promise.reject(new Error('no fetch here')); }) as typeof fetch;
  try {
    for (const [name, e] of entries) {
      if (e.exempt !== undefined) continue;
      const fn = exported[name];
      if (!isFn(fn)) continue;
      try { await Reflect.apply(fn, undefined, e.args(config)); } catch (err) { out.push(`${name}: threw with its example args (${err instanceof Error ? err.message : 'not an error'}): give valid example args`); }
      if (calls.length > 0) out.push(`${name}: listed in NOT_ENDPOINTS and it called fetch (${calls.join(', ')}): it is an endpoint, give it a row`);
      calls.length = 0;
    }
  } finally { globalThis.fetch = realFetch; }
  return out;
}

interface Sent { readonly url: string; readonly method: string; readonly body: string | undefined }
type Failed = Extract<ParseResult<unknown>, { ok: false }>;
const isResult = (v: unknown): v is ParseResult<unknown> => typeof v === 'object' && v !== null && 'ok' in v && typeof v.ok === 'boolean';

type Serve = { readonly kind: 'response'; readonly status: number; readonly headers: Record<string, string>; readonly text: string } | { readonly kind: 'reject' } | { readonly kind: 'abort' };

/** Call the named exported function with a fake fetch that serves `serve`; what it sent and the spec `request` received are recorded. */
async function callRow(row: Row, serve: Serve): Promise<{ result: ParseResult<unknown>; sent: Sent[]; spec: Record<string, unknown> | undefined }> {
  const sent: Sent[] = [];
  const config: ClientConfig = {
    baseUrl: BASE,
    credentials: 'omit',
    headers: {},
    timeoutMs: 5000,
    fetch: (url, init) => {
      sent.push({ url, method: init.method, body: init.body });
      return serve.kind === 'reject' ? Promise.reject(new TypeError('Failed to fetch')) : Promise.resolve(responseOf(serve.kind === 'response' ? serve.status : 200, serve.kind === 'response' ? serve.headers : {}, serve.kind === 'response' ? serve.text : ''));
    },
  };
  const controller = new AbortController();
  if (serve.kind === 'abort') controller.abort();
  const fn: unknown = Reflect.get(pkg, row.name);
  if (typeof fn !== 'function') throw new Error(`${row.name} is not an exported function`);
  seen.specs.length = 0;
  const result: unknown = await Reflect.apply(fn, undefined, row.args(config, { signal: controller.signal }));
  if (!isResult(result)) throw new Error(`${row.name} did not return a result`);
  if (seen.specs.length !== 1) throw new Error(`${row.name} called request ${seen.specs.length} times`);
  return { result, sent, spec: seen.specs[0] };
}
const respond = (status: number, headers: Record<string, string>, text: string): Serve => ({ kind: 'response', status, headers, text });

const verdict = (r: ParseResult<unknown>): { ok: true; value: unknown } | { ok: false; error: Failed['error'] } => (r.ok ? { ok: true, value: r.value } : { ok: false, error: r.error });
const labelOf = (row: Row): string => `${row.name} <- ${row.fixture}`;
const bodyOfRow = (row: Row): Json => {
  const b = loadFixture(row.fixture).body;
  if (b === undefined) throw new Error(`${row.fixture} has no body`);
  return b;
};
const jsonRows = ENDPOINTS.filter((r): r is JsonRow => r.noContent !== true);
const emptyRows = ENDPOINTS.filter((r): r is EmptyRow => r.noContent === true);
/** Every fixture of the row's schema (its target): the bodies an endpoint of that schema must hand back unchanged. */
const targetFixtures = (row: JsonRow): string[] => TARGETS.filter((t) => t.schema === row.schema).map((t) => t.fixture);

/** The error table of a row: what each failure of the network or the server must come back as, from the function itself. */
export interface ErrorCase { readonly name: string; readonly serve: Serve; readonly want: Record<string, unknown>; readonly sent: number }
export function errorTable(row: Row): ErrorCase[] {
  const f = loadFixture(row.fixture);
  const text = row.noContent === true ? '' : JSON.stringify(f.body);
  const out: ErrorCase[] = [
    { name: 'network failure', serve: { kind: 'reject' }, want: { kind: 'network', reason: 'failed' }, sent: 1 },
    { name: 'abort', serve: { kind: 'abort' }, want: { kind: 'network', reason: 'abort' }, sent: 0 },
    ...[401, 403, 404, 429, 500].map((status) => ({ name: `status ${status}`, serve: respond(status, f.headers, text), want: { kind: 'http', status }, sent: 1 })),
  ];
  if (row.noContent !== true) {
    out.push({ name: 'wrong content type', serve: respond(f.status, { ...f.headers, 'content-type': 'text/html' }, text), want: { kind: 'body', reason: 'content-type' }, sent: 1 });
    out.push({ name: 'truncated body', serve: respond(f.status, f.headers, text.slice(0, Math.floor(text.length / 2))), want: { kind: 'body', reason: 'invalid-json' }, sent: 1 });
    for (const status of [200, 201, 202].filter((s) => s !== f.status)) out.push({ name: `wrong 2xx ${status}`, serve: respond(status, f.headers, text), want: { kind: 'http', status }, sent: 1 });
  }
  return out;
}
export const ERROR_TABLE_JSON = ['network failure', 'abort', 'status 401', 'status 403', 'status 404', 'status 429', 'status 500', 'wrong content type', 'truncated body'];

describe('endpoints: the exported surface is only functions, types and pinned values; every function has a row or a pinned entry', () => {
  it('control: the exported surface is read from src/index.ts and holds functions and non-functions', () => {
    const fns = Object.entries(pkg).filter(([, v]) => isFn(v)).map(([k]) => k);
    expect(fns).toContain('getAccount');
    expect(fns).toContain('request');
    expect(typeof pkg.MAX_TIMEOUT_MS).toBe('number');
  });
  it('src/index.ts exports no object, class or unpinned value, and no function with properties (nothing callable hides in a value)', () => {
    expect(exportProblems(pkg, PINNED_VALUES)).toEqual([]);
  });
  it('control: an exported object, a class, a function with a method, an unpinned constant and a stale pin are each named', () => {
    const accounts = { get: () => 1 };
    const withProp = Object.assign(() => 1, { sub: () => 2 });
    class Hidden { run(): number { return 1; } }
    expect(exportProblems({ ...pkg, accounts }, PINNED_VALUES).join()).toContain('accounts: a object value');
    expect(exportProblems({ ...pkg, Hidden }, PINNED_VALUES).join()).toContain('Hidden: a class');
    expect(exportProblems({ ...pkg, withProp }, PINNED_VALUES).join()).toContain('withProp: a function with properties (sub)');
    expect(exportProblems({ ...pkg, LIMIT: 5 }, PINNED_VALUES).join()).toContain('LIMIT: a number value');
    expect(exportProblems(pkg, [...PINNED_VALUES, 'GONE']).join()).toContain('GONE: pinned');
    expect(exportProblems({ ...pkg, plain: () => 1 }, PINNED_VALUES)).toEqual([]);
  });
  it('the package.json exports map is exactly "." (a sub-path export would bypass the index and every rule on it)', () => {
    const manifest: unknown = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8'));
    expect(isObj(manifest as Json) ? (manifest as { exports?: unknown }).exports : undefined).toEqual({ '.': './src/index.ts' });
  });
  it('every exported function is a row of ENDPOINTS or an entry of NOT_ENDPOINTS, and every row and entry names a real function', () => {
    expect(coverageProblems(pkg, ENDPOINTS, NOT_ENDPOINTS)).toEqual([]);
  });
  it('NOT_ENDPOINTS is PINNED: its exact names are a sorted literal here (a new entry is a diff in two places), and so are the two exemptions', () => {
    const names = [...NOT_ENDPOINTS.keys()].sort();
    const pins = `NOT_ENDPOINTS and PINNED_NOT_ENDPOINTS (test/endpoints.test.ts) must list the same names: a helper that is not an endpoint is pinned in BOTH, with its reason (README, "Adding an endpoint", step 8). In NOT_ENDPOINTS only: [${names.filter((k) => !PINNED_NOT_ENDPOINTS.includes(k)).join(', ')}]; in PINNED_NOT_ENDPOINTS only: [${PINNED_NOT_ENDPOINTS.filter((k) => !names.includes(k)).join(', ')}]`;
    expect([...NOT_ENDPOINTS.keys()].sort(), pins).toEqual([...PINNED_NOT_ENDPOINTS]);
    expect([...NOT_ENDPOINTS].filter(([, e]) => e.exempt !== undefined).map(([k]) => k).sort()).toEqual([...PINNED_EXEMPT]);
  });
  it('every NOT_ENDPOINTS entry is PROVEN: called with its example args, with a fetch spy on config.fetch and globalThis, it never fetches', async () => {
    expect(await notEndpointProblems(pkg, NOT_ENDPOINTS)).toEqual([]);
  });
  it('control: an entry that fetches, one that throws on its example args, and an entry with no reason are each named', async () => {
    const sneaky = (c: ClientConfig): Promise<unknown> => c.fetch('https://api.example.test/x', { method: 'GET', headers: {}, credentials: 'omit', signal: new AbortController().signal }).catch(() => null);
    const entry: NotEndpoint = { reason: 'helper', args: (c) => [c] };
    expect((await notEndpointProblems({ sneaky }, new Map([['sneaky', entry]]))).join()).toContain('it called fetch');
    expect((await notEndpointProblems({ boom: () => { throw new Error('x'); } }, new Map([['boom', entry]]))).join()).toContain('threw with its example args');
    expect(coverageProblems({ ...pkg, quiet: () => 1 }, ENDPOINTS, new Map([...NOT_ENDPOINTS, ['quiet', { ...entry, reason: ' ' }]])).join()).toContain('needs a reason');
  });
  it('control: a new exported function with no row is named, with the step to follow; a row or entry for nothing is named too', () => {
    const withNew = { ...pkg, controlNewEndpoint: () => Promise.resolve({ ok: true }) };
    const problems = coverageProblems(withNew, ENDPOINTS, NOT_ENDPOINTS);
    expect(problems).toHaveLength(1);
    expect(problems[0]).toContain('controlNewEndpoint');
    expect(problems[0]).toContain('step 8');
    const extraRow: Row = { name: 'controlNewEndpoint', args: (c) => [c], fixture: 'account-get.200.json', method: 'GET', url: BASE, schema: pkg.AccountSchema };
    expect(coverageProblems(withNew, [...ENDPOINTS, extraRow], NOT_ENDPOINTS), 'a row clears it').toEqual([]);
    expect(coverageProblems(withNew, ENDPOINTS, new Map([...NOT_ENDPOINTS, ['controlNewEndpoint', { reason: 'sends nothing', args: () => [] }]])), 'a listed reason clears it (the pin and the proof are separate tests)').toEqual([]);
    expect(coverageProblems(pkg, [...ENDPOINTS, { ...extraRow, name: 'getNothing' }], NOT_ENDPOINTS).join('\n')).toContain('getNothing');
    expect(coverageProblems(pkg, ENDPOINTS, new Map([...NOT_ENDPOINTS, ['gone', { reason: 'was removed', args: () => [] }]])).join('\n')).toContain('stale entry');
    expect(coverageProblems(pkg, ENDPOINTS, new Map([...NOT_ENDPOINTS, ['getAccount', { reason: 'wrongly listed', args: () => [] }]])).join('\n')).toContain('both a row');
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

describe('endpoints: a row is bound to its schema, and its request to the request its fixture recorded', () => {
  it('every JSON row names a schema that is a TARGETS schema, and its fixture is one of that target\'s fixtures', () => {
    for (const row of jsonRows) {
      expect(row.schema, `${labelOf(row)}: a JSON row names its schema`).toBeDefined();
      expect(TARGETS.some((t) => t.schema === row.schema), `${labelOf(row)}: the schema is no TARGETS entry of test/support/targets.ts`).toBe(true);
      expect(targetFixtures(row), `${labelOf(row)}: the fixture is not one of the fixtures of the row's schema`).toContain(row.fixture);
    }
  });
  it('the fixtures of each row\'s schema show it whole together (every array with an element; every nullable as null and as a value), as the replay requires of TARGETS', () => {
    for (const row of jsonRows) expect(showsProblems(row.schema, TARGETS), labelOf(row)).toEqual([]);
  });
  it('the schema the function hands to `request` IS the row\'s schema object (identity, seen at the request boundary), and the success status it declares is the fixture\'s', async () => {
    for (const row of jsonRows) {
      const f = loadFixture(row.fixture);
      const { spec } = await callRow(row, respond(f.status, f.headers, JSON.stringify(f.body)));
      expect(spec?.['schema'], `${labelOf(row)}: not the schema the row names`).toBe(row.schema);
      expect(spec?.['expect'] ?? 'json', labelOf(row)).toBe('json');
      expect((spec?.['status'] as number | undefined) ?? 200, `${labelOf(row)}: the declared success status`).toBe(f.status);
    }
    for (const row of emptyRows) {
      const { spec } = await callRow(row, respond(loadFixture(row.fixture).status, {}, ''));
      expect(spec?.['expect'], labelOf(row)).toBe('no-content');
      expect(spec?.['schema'], `${labelOf(row)}: a no-content endpoint has no schema`).toBeUndefined();
    }
  });
  it('the method and URL a row says are the ones its fixture recorded (a row reusing a fixture recorded for another call is wrong: record its own)', () => {
    for (const row of ENDPOINTS) {
      const f = loadFixture(row.fixture);
      expect(row.method, `${labelOf(row)}: the fixture was recorded for ${f.request.method}`).toBe(f.request.method);
      expect(row.url, `${labelOf(row)}: the fixture was recorded for ${f.request.path}`).toBe(`${BASE}${f.request.path}`);
    }
  });
  it('control: a JSON row with no schema, a schema no target has, and a fixture of another schema are each named', () => {
    const lone = z.strictObject({ id: z.int() });
    expect(TARGETS.some((t) => t.schema === lone)).toBe(false);
    const accountRow = jsonRows[0] as JsonRow;
    expect(targetFixtures({ ...accountRow, schema: lone })).toEqual([]);
    expect(targetFixtures({ ...accountRow, schema: pkg.AccountPageSchema })).not.toContain(accountRow.fixture);
    expect(showsProblems(lone, TARGETS)).toEqual(['no target has this schema']);
  });
});

describe('endpoints: every good answer comes back unchanged, and the request is the one the row says', () => {
  const same = (res: ParseResult<unknown>, body: Json, label: string): void => {
    expect(res.ok, label).toBe(true);
    if (!res.ok) return;
    expect(res.value, label).toStrictEqual(body);
    expect(JSON.stringify(res.value), `${label}: key order`).toBe(JSON.stringify(body));
  };
  it('each row, the good fixture: ok, a value that STRICT-EQUALS the fixture body (nothing dropped, added or rewritten), and the method / URL / body sent', async () => {
    for (const row of jsonRows) {
      const f = loadFixture(row.fixture);
      const { result, sent } = await callRow(row, respond(f.status, f.headers, JSON.stringify(f.body)));
      same(result, bodyOfRow(row), labelOf(row));
      expect(sent, labelOf(row)).toEqual([{ url: row.url, method: row.method, body: row.body }]);
    }
  });
  it('each row, every other fixture of its schema served under this row\'s status: ok, strict-equal to the body served (a richer body is not a different endpoint)', async () => {
    for (const row of jsonRows) {
      const f = loadFixture(row.fixture);
      for (const other of targetFixtures(row)) {
        const ob = loadFixture(other).body;
        if (ob === undefined) throw new Error(`${other} has no body`);
        same((await callRow(row, respond(f.status, f.headers, JSON.stringify(ob)))).result, ob, `${labelOf(row)} serving ${other}`);
      }
    }
  });
  it('each row, every fixture of its schema with each string leaf the schema accepts rewritten to a marker (spaces, mixed case, non-ASCII) and each number to another in-range value: the value comes back strict-equal to what was served (nothing trimmed, folded, rounded or defaulted, whatever the fixtures show)', async () => {
    let replaced = 0;
    for (const row of jsonRows) {
      const f = loadFixture(row.fixture);
      for (const other of targetFixtures(row)) {
        const ob = loadFixture(other).body;
        if (ob === undefined) throw new Error(`${other} has no body`);
        const probe = passThroughBody(row.schema, ob);
        replaced += probe.replaced;
        if (process.env['API_CLIENT_PROBE_LIST'] !== undefined) console.log(`probe ${labelOf(row)} serving ${other}: substituted [${probe.substituted.join(' ')}] skipped [${probe.skipped.join(' ')}]`);
        same((await callRow(row, respond(f.status, f.headers, JSON.stringify(probe.body)))).result, probe.body, `${labelOf(row)} serving ${other} with marked leaves (substituted: ${probe.substituted.join(' ') || 'none'}; skipped, kept as served: ${probe.skipped.join(' ') || 'none'})`);
      }
    }
    expect(replaced, 'the probe replaced some leaves (a probe that changes nothing proves nothing)').toBeGreaterThan(0);
  });
  it('control: the probe changes a free string and a number, leaves a decimal, an enum and a tied count alone, and a function that trims is named by it', () => {
    const schema = z.strictObject({ memo: z.string(), amount: z.string().regex(/^[0-9]+$/), status: z.enum(['a', 'b']), qty: z.int().positive() });
    const probe = passThroughBody(schema, { memo: 'x', amount: '12', status: 'a', qty: 3 });
    expect(probe.body).toStrictEqual({ memo: MARKER, amount: '12', status: 'a', qty: 80 });
    expect(probe.replaced).toBe(2);
    const trimmed = (b: Json): Json => (isObj(b) && typeof b['memo'] === 'string' ? { ...b, memo: b['memo'].trim() } : b);
    expect(trimmed(probe.body)).not.toStrictEqual(probe.body);
  });
  it('control: a string bounded under the marker (`.min(1).max(8)`) and a bounded integer are still substituted, the ladder says which leaves were and were not, and a trimming function is RED against it', () => {
    const schema = z.strictObject({ code: z.string().min(1).max(8), n: z.int().min(1).max(4), exact: z.string().length(7), amount: z.string().regex(/^[0-9]+$/), tag: z.string().max(1) });
    const probe = passThroughBody(schema, { code: 'abc', n: 3, exact: 'abcdefg', amount: '12', tag: 'x' });
    expect(probe.body).toStrictEqual({ code: MARKERS[3], n: 4, exact: 'abcdefg', amount: '12', tag: 'x' });
    expect(probe.substituted).toEqual(['$.code', '$.n']);
    expect(probe.skipped, 'a leaf no rung fits (an exact length, a pattern, a one-character bound) is named, not hidden').toEqual(['$.exact', '$.amount', '$.tag']);
    for (const m of MARKERS) expect(m !== m.trim() && /[^\x00-\x7f]/.test(m), `the rung ${JSON.stringify(m)} keeps an edge space and a non-ASCII character`).toBe(true);
    const trimming = (b: Json): Json => (isObj(b) && typeof b['code'] === 'string' ? { ...b, code: b['code'].trim() } : b);
    expect(trimming(probe.body), 'the trimming function changes the probed body: the probe names it').not.toStrictEqual(probe.body);
    expect(trimming({ code: 'abc', n: 3, exact: 'abcdefg', amount: '12', tag: 'x' }), 'the served body alone shows nothing to trim').toStrictEqual({ code: 'abc', n: 3, exact: 'abcdefg', amount: '12', tag: 'x' });
  });
  it('each no-content row: ok with an undefined value for the recorded empty answer, and the request it says', async () => {
    expect(emptyRows.length, 'a no-content row with a 204 and one with a 205').toBeGreaterThanOrEqual(2);
    for (const row of emptyRows) {
      const f = loadFixture(row.fixture);
      expect([204, 205], labelOf(row)).toContain(f.status);
      const { result, sent } = await callRow(row, respond(f.status, f.headers, ''));
      expect(result, labelOf(row)).toEqual({ ok: true, value: undefined });
      expect(sent, labelOf(row)).toEqual([{ url: row.url, method: row.method, body: row.body }]);
    }
  });
});

describe('endpoints: every bad variant of the good body is a typed error from the function itself', () => {
  async function run(row: Row, body: Json): Promise<{ ok: true; value: unknown } | { ok: false; error: Failed['error'] }> {
    const f = loadFixture(row.fixture);
    return verdict((await callRow(row, respond(f.status, f.headers, JSON.stringify(body)))).result);
  }
  const closedAt = (row: JsonRow) => (path: readonly (string | number)[]): 'enum' | 'literal' | null => closedValues(schemaAt(row.schema, path))?.kind ?? null;

  it('an unknown key at every object level (the top level, every nested object, every object in an array) is a schema error at that object', async () => {
    for (const row of jsonRows) {
      const body = bodyOfRow(row);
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
      const body = bodyOfRow(row);
      const variants = removedVariants(body);
      expect(variants.length, `${labelOf(row)}: one per object field`).toBe(nodes(body).filter((n) => typeof n.path[n.path.length - 1] === 'string').length);
      for (const v of variants) {
        const label = `${labelOf(row)} remove ${v.at}`;
        expect(schemaErrorProblem(await run(row, v.body), v.at, 'type', label, v.body), label).toBeNull();
      }
    }
  });
  it('each leaf (and node) type-flipped is a schema error at that node; a null on a listed nullable is accepted AND comes back as that very body', async () => {
    for (const row of jsonRows) {
      const body = bodyOfRow(row);
      const variants = flipVariants(body, closedAt(row));
      expect(variants.length, `${labelOf(row)}: at least two flips per node`).toBeGreaterThanOrEqual(2 * nodes(body).length);
      for (const v of variants) {
        const label = `${labelOf(row)} flip ${v.at} -> ${JSON.stringify(v.flip)}`;
        const res = await run(row, v.body);
        if (v.flip === null && (row.nullable ?? []).includes(gram(v.path))) {
          expect(res.ok, label).toBe(true);
          if (res.ok) {
            expect(res.value, `${label}: the null must come back as null, not a blank or a default`).toStrictEqual(v.body);
            expect(JSON.stringify(res.value), `${label}: key order`).toBe(JSON.stringify(v.body));
          }
          continue;
        }
        expect(schemaErrorProblem(res, v.at, 'type', label, v.body), label).toBeNull();
      }
    }
  });
  it('the error table: a network failure, an abort, 401, 403, 404, 429, 500, a wrong content type, a cut body and a wrong 2xx are each the right typed error (and the good body is never returned)', async () => {
    let cases = 0;
    for (const row of ENDPOINTS) {
      const table = errorTable(row);
      expect(table.map((c) => c.name).slice(0, row.noContent === true ? 7 : ERROR_TABLE_JSON.length), labelOf(row)).toEqual(row.noContent === true ? ERROR_TABLE_JSON.slice(0, 7) : ERROR_TABLE_JSON);
      for (const c of table) {
        const { result, sent } = await callRow(row, c.serve);
        expect(result, `${labelOf(row)}: ${c.name}`).toMatchObject({ ok: false, error: c.want });
        expect(sent.length, `${labelOf(row)}: ${c.name}: requests sent`).toBe(c.sent);
        cases++;
      }
    }
    // computed from the rows, not from errorTable: 7 for each no-content row, 9 plus the wrong 2xx statuses (the two not equal to the fixture's) for a JSON row
    expect(cases).toBe(emptyRows.length * 7 + jsonRows.length * (9 + 2));
  });
  it('a no-content endpoint: a body on the 204 / 205, a 200 with or without a body, and any other 2xx are a body error unexpected-body', async () => {
    for (const row of emptyRows) {
      const f = loadFixture(row.fixture);
      for (const text of ['{}', 'null', 'x', ' ']) {
        const r = await callRow(row, respond(f.status, f.headers, text));
        expect(r.result, `${labelOf(row)} body ${JSON.stringify(text)}`).toMatchObject({ ok: false, error: { kind: 'body', reason: 'unexpected-body' } });
      }
      for (const status of [200, 201, 202]) {
        for (const text of ['', '{"deleted":true}']) expect((await callRow(row, respond(status, f.headers, text))).result, `${labelOf(row)} ${status} ${JSON.stringify(text)}`).toMatchObject({ ok: false, error: { kind: 'body', reason: 'unexpected-body' } });
      }
    }
  });
});
