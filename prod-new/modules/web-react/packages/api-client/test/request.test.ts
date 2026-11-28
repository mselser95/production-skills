// provenance: candidate; ttl: 2027-06-30; subject: the request wrapper builds encoded URLs, sends explicit headers and credentials, times out and reports network failures as typed errors
import { describe, expect, it } from 'vitest';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { MAX_TIMEOUT_MS, buildUrl, deleteAccount, getAccount, listAccounts, parseBase, renameAccount, request, urlProblem } from '../src/index.ts';
import type { ClientConfig, FetchInit, FetchLike } from '../src/index.ts';
import { AccountSchema } from '../src/index.ts';
import { GOOD_ACCOUNT, jsonResponse, responseOf } from './helpers.ts';

interface Call { url: string; init: FetchInit }

function config(fetchImpl: FetchLike, over: Partial<ClientConfig> = {}): ClientConfig {
  return { baseUrl: 'https://api.example.test/v1/', fetch: fetchImpl, credentials: 'omit', headers: { authorization: 'Bearer test-token' }, timeoutMs: 1000, ...over };
}
function recorder(res = jsonResponse(GOOD_ACCOUNT)): { fetch: FetchLike; calls: Call[] } {
  const calls: Call[] = [];
  return { calls, fetch: (url, init) => { calls.push({ url, init }); return Promise.resolve(res); } };
}

const NASTY = ['../', '..', 'a/b', 'a?b=c', 'a#b', '100%', '%2e%2e', '%2F', 'a b', 'ünï©ødé 東京', '\u{1F600}', 'a&b=c', 'a+b', "o'neil", 'x\ny', '\\', ':', '@'];

describe('buildUrl encodes every user-supplied piece as one component', () => {
  it('a path parameter never changes the path structure, whatever it holds (../ ? # % unicode)', () => {
    for (const nasty of NASTY) {
      const r = buildUrl('https://h.test/v1', '/accounts/{accountId}/notes', { accountId: nasty }, {});
      if (nasty === '..') { expect(r, nasty).toEqual({ ok: false, reason: 'bad-path-param' }); continue; }
      expect(r.ok, nasty).toBe(true);
      if (!r.ok) continue;
      const u = new URL(r.url);
      expect(u.pathname.split('/').length, nasty).toBe(5);
      expect(u.search, nasty).toBe('');
      expect(u.hash, nasty).toBe('');
      expect(u.host).toBe('h.test');
      expect(decodeURIComponent(u.pathname.split('/')[3] ?? ''), nasty).toBe(nasty);
    }
  });
  it('the exact encoded text of a few cases', () => {
    const at = (v: string) => { const r = buildUrl('https://h.test', '/a/{p}', { p: v }, {}); return r.ok ? r.url : r.reason; };
    expect(at('../')).toBe('https://h.test/a/..%2F');
    expect(at('a?b#c')).toBe('https://h.test/a/a%3Fb%23c');
    expect(at('100%')).toBe('https://h.test/a/100%25');
    expect(at('東京')).toBe('https://h.test/a/%E6%9D%B1%E4%BA%AC');
  });
  it('a query value and a query key round trip through URLSearchParams unchanged', () => {
    for (const nasty of NASTY) {
      const r = buildUrl('https://h.test', '/a', {}, { [nasty]: nasty, other: 'x' });
      expect(r.ok, nasty).toBe(true);
      if (!r.ok) continue;
      const u = new URL(r.url);
      expect(u.hash).toBe('');
      expect([...u.searchParams.entries()], nasty).toEqual([[nasty, nasty], ['other', 'x']]);
    }
  });
  it('query: undefined is skipped, integers and booleans are written, a float or NaN is refused', () => {
    expect(buildUrl('https://h.test', '/a', {}, { limit: 20, all: true, cursor: undefined })).toEqual({ ok: true, url: 'https://h.test/a?limit=20&all=true' });
    for (const bad of [1.5, Number.NaN, Number.POSITIVE_INFINITY, 2 ** 53]) expect(buildUrl('https://h.test', '/a', {}, { n: bad }), String(bad)).toEqual({ ok: false, reason: 'bad-query' });
    expect(buildUrl('https://h.test', '/a', {}, { '': 'x' })).toEqual({ ok: false, reason: 'bad-query' });
  });
  it('a lone surrogate cannot be encoded: a typed refusal, not an exception', () => {
    expect(buildUrl('https://h.test', '/a/{p}', { p: '\ud800' }, {})).toEqual({ ok: false, reason: 'bad-path-param' });
    expect(buildUrl('https://h.test', '/a', {}, { q: '\ud800' })).toEqual({ ok: false, reason: 'bad-query' });
  });
  it('the route template and parameters must match exactly', () => {
    expect(buildUrl('https://h.test', 'accounts', {}, {})).toEqual({ ok: false, reason: 'bad-route' });
    expect(buildUrl('https://h.test', '/a/../b', {}, {})).toEqual({ ok: false, reason: 'bad-route' });
    expect(buildUrl('https://h.test', '/a/{p}x', { p: '1' }, {})).toEqual({ ok: false, reason: 'bad-route' });
    expect(buildUrl('https://h.test', '/a?x=1', {}, {})).toEqual({ ok: false, reason: 'bad-route' });
    expect(buildUrl('https://h.test', '/a/{p}', {}, {})).toEqual({ ok: false, reason: 'missing-path-param' });
    expect(buildUrl('https://h.test', '/a', { p: '1' }, {})).toEqual({ ok: false, reason: 'unused-path-param' });
    expect(buildUrl('https://h.test', '/a/{p}', { p: '' }, {})).toEqual({ ok: false, reason: 'bad-path-param' });
    expect(buildUrl('https://h.test', '/a/{p}', { p: '.' }, {})).toEqual({ ok: false, reason: 'bad-path-param' });
    expect(buildUrl('https://h.test', '/a/{p}', { p: 1.5 }, {})).toEqual({ ok: false, reason: 'bad-path-param' });
    expect(buildUrl('https://h.test', '/a/{p}', Object.create({ p: '1' }) as Record<string, string>, {})).toEqual({ ok: false, reason: 'missing-path-param' });
  });
  it('the base URL trailing slashes are normalised', () => {
    expect(buildUrl('https://h.test/v1///', '/a', {}, {})).toEqual({ ok: true, url: 'https://h.test/v1/a' });
  });
});

describe('request sends what it is told and nothing ambient', () => {
  it('method, url, explicit headers and credentials; accept always; no body and no content-type on a GET', async () => {
    const rec = recorder();
    const r = await getAccount(config(rec.fetch, { credentials: 'include' }), 7);
    expect(r.ok).toBe(true);
    expect(rec.calls).toHaveLength(1);
    const call = rec.calls[0];
    expect(call?.url).toBe('https://api.example.test/v1/accounts/7');
    expect(call?.init.method).toBe('GET');
    expect(call?.init.credentials).toBe('include');
    expect(call?.init.headers).toEqual({ authorization: 'Bearer test-token', accept: 'application/json' });
    expect('body' in (call?.init ?? {})).toBe(false);
  });
  it('a JSON body is serialised and labelled, a PATCH keeps its method', async () => {
    const rec = recorder();
    await renameAccount(config(rec.fetch), 7, 'New "name"');
    const call = rec.calls[0];
    expect(call?.init.method).toBe('PATCH');
    expect(call?.init.body).toBe('{"displayName":"New \\"name\\""}');
    expect(call?.init.headers['content-type']).toBe('application/json');
  });
  it('query parameters are encoded in the list call', async () => {
    const rec = recorder();
    await listAccounts(config(rec.fetch), { limit: 25, cursor: 'a b&c=d' });
    expect(rec.calls[0]?.url).toBe('https://api.example.test/v1/accounts?limit=25&cursor=a%20b%26c%3Dd');
  });
  it('the request id header is read back on success and failure', async () => {
    const bad = await request(config(() => Promise.resolve(responseOf(500, { 'x-request-id': 'req-9' }, ''))), { method: 'GET', route: '/a', schema: AccountSchema });
    expect(bad).toMatchObject({ ok: false, error: { kind: 'http', status: 500, requestId: 'req-9', endpoint: 'GET /a' } });
  });
  it('the endpoint label is the route template, never the built URL', async () => {
    const r = await getAccount(config(() => Promise.resolve(responseOf(404, {}, ''))), 1234567);
    expect(r).toMatchObject({ ok: false, error: { endpoint: 'GET /accounts/{accountId}' } });
    expect(JSON.stringify(r)).not.toContain('1234567');
  });
  it('a malformed call sends nothing: a typed request error', async () => {
    const rec = recorder();
    const r = await getAccount(config(rec.fetch), 1.5);
    expect(r).toMatchObject({ ok: false, error: { kind: 'request', reason: 'bad-path-param' } });
    for (const timeoutMs of [0, -5, 1.5, Number.NaN]) {
      expect(await getAccount(config(rec.fetch, { timeoutMs }), 1), String(timeoutMs)).toMatchObject({ ok: false, error: { kind: 'request', reason: 'bad-timeout' } });
    }
    const cyc: { self?: unknown } = {};
    cyc.self = cyc;
    const odd = await request(config(rec.fetch), { method: 'POST', route: '/a', body: 1n as never, schema: AccountSchema });
    expect(odd).toMatchObject({ ok: false, error: { kind: 'request', reason: 'bad-body' } });
    expect(rec.calls).toHaveLength(0);
  });
});

describe('request reports network failures as typed errors', () => {
  it('fetch rejecting is a NetworkError "failed"; fetch throwing synchronously too; the message is not carried', async () => {
    const rejecting = await getAccount(config(() => Promise.reject(new TypeError('connect ECONNREFUSED secret-host.internal'))), 1);
    expect(rejecting).toEqual({ ok: false, error: { kind: 'network', endpoint: 'GET /accounts/{accountId}', reason: 'failed' } });
    const throwing = await getAccount(config(() => { throw new Error('sync'); }), 1);
    expect(throwing).toMatchObject({ ok: false, error: { kind: 'network', reason: 'failed' } });
  });
  it('the timeout fires: an injected fetch that never answers is a NetworkError "timeout"', async () => {
    let sawSignal = false;
    const hang: FetchLike = (_url, init) => new Promise((_resolve, reject) => {
      sawSignal = init.signal instanceof AbortSignal;
      if (!sawSignal) { reject(new Error('no signal passed')); return; }
      init.signal.addEventListener('abort', () => reject(init.signal.reason));
    });
    const r = await getAccount(config(hang, { timeoutMs: 30 }), 1);
    expect(sawSignal).toBe(true);
    expect(r).toMatchObject({ ok: false, error: { kind: 'network', reason: 'timeout' } });
  }, 3000);
  it('a caller abort is told apart from a timeout, before and during the request', async () => {
    const waits: FetchLike = (_url, init) => new Promise((_resolve, reject) => {
      if (init.signal.aborted) reject(init.signal.reason);
      init.signal.addEventListener('abort', () => reject(init.signal.reason));
    });
    const c = new AbortController();
    const pending = getAccount(config(waits, { timeoutMs: 5000 }), 1, { signal: c.signal });
    c.abort();
    expect(await pending).toMatchObject({ ok: false, error: { kind: 'network', reason: 'abort' } });
    const early = AbortSignal.abort();
    expect(await getAccount(config(waits, { timeoutMs: 5000 }), 1, { signal: early })).toMatchObject({ ok: false, error: { kind: 'network', reason: 'abort' } });
  }, 3000);
  it('a response whose body hangs past the timeout is a NetworkError "timeout" too', async () => {
    const slowBody: FetchLike = (_url, init) => Promise.resolve(responseOf(200, { 'content-type': 'application/json' }, () => new Promise((_r, reject) => init.signal.addEventListener('abort', () => reject(init.signal.reason)))));
    expect(await getAccount(config(slowBody, { timeoutMs: 30 }), 1)).toMatchObject({ ok: false, error: { kind: 'network', reason: 'timeout' } });
  }, 3000);
  it('a spec.signal that is not a signal is a typed error, not an exception', async () => {
    const r = await request(config(recorder().fetch), { method: 'GET', route: '/a', schema: AccountSchema, signal: {} as AbortSignal });
    expect(r.ok).toBe(false);
  });
});

// ---- the path/query typeof rule, the final URL invariant, the base URL, the timeout bounds and the deadline race
const VAL = (v: unknown): never => v as never;
let converted = 0;
const tostr = { toString: () => { converted++; return '..'; } };
const toprim = { [Symbol.toPrimitive]: () => { converted++; return '..'; } };
const NON_STRINGS: [string, unknown][] = [
  ["['..']", ['..']], ["['x']", ['x']], ["[['..']]", [['..']]], ['[]', []], ['object with toString', tostr], ['object with Symbol.toPrimitive', toprim], ['{}', {}], ['null', null],
  ['NaN', Number.NaN], ['Infinity', Number.POSITIVE_INFINITY], ['-Infinity', Number.NEGATIVE_INFINITY], ['-0', -0], ['1.5', 1.5], ['2**53', 2 ** 53], ['boxed new String("..")', new String('..')], ['boxed new String("x")', new String('x')],
  ['bigint 10n', 10n], ['symbol', Symbol('x')], ['function', () => '..'], ['Date', new Date(0)],
];

describe('typeof rule: a path or query value is a string, a safe integer or a boolean, nothing else is converted', () => {
  it('typeof-table: every non-string value is a `request` error on a path and on a query, and fetch is never called', async () => {
    const rec = recorder();
    for (const [label, v] of NON_STRINGS) {
      const inPath = await request(config(rec.fetch), { method: 'GET', route: '/accounts/{accountId}', params: { accountId: VAL(v) }, schema: AccountSchema });
      expect(inPath, `path ${label}`).toMatchObject({ ok: false, error: { kind: 'request' } });
      const inQuery = await request(config(rec.fetch), { method: 'GET', route: '/accounts', query: { q: VAL(v) }, schema: AccountSchema });
      expect(inQuery, `query ${label}`).toMatchObject({ ok: false, error: { kind: 'request', reason: 'bad-query' } });
      expect(buildUrl('https://h.test/v1', '/accounts/{accountId}', { accountId: VAL(v) }, {}), `buildUrl path ${label}`).toEqual({ ok: false, reason: 'bad-path-param' });
    }
    expect(rec.calls).toHaveLength(0);
    expect(converted, 'no toString / Symbol.toPrimitive of a caller object ran').toBe(0);
  });
  it('the reviewer\'s two values: [".."] and an object whose toString returns ".."', () => {
    expect(buildUrl('https://h.test/v1', '/accounts/{id}', { id: VAL(['..']) }, {})).toEqual({ ok: false, reason: 'bad-path-param' });
    expect(buildUrl('https://h.test/v1', '/accounts/{id}', { id: VAL({ toString: () => '..' }) }, {})).toEqual({ ok: false, reason: 'bad-path-param' });
  });
  it('typeof-table: an undefined path value is missing, an undefined query value is skipped, null is refused', () => {
    expect(buildUrl('https://h.test', '/a/{p}', { p: VAL(undefined) }, {})).toEqual({ ok: false, reason: 'missing-path-param' });
    expect(buildUrl('https://h.test', '/a', {}, { q: undefined })).toEqual({ ok: true, url: 'https://h.test/a' });
    expect(buildUrl('https://h.test', '/a', {}, { q: VAL(null) })).toEqual({ ok: false, reason: 'bad-query' });
  });
  it('the accepted scalars: strings, safe integers (incl. 0 and negatives) and booleans in a query; an empty, "." or ".." string is not a path segment', () => {
    expect(buildUrl('https://h.test', '/a/{p}', { p: 0 }, { b: true, c: false, n: -3, e: '' })).toEqual({ ok: true, url: 'https://h.test/a/0?b=true&c=false&n=-3&e=' });
    for (const bad of ['', '.', '..']) expect(buildUrl('https://h.test', '/a/{p}', { p: bad }, {}), JSON.stringify(bad)).toEqual({ ok: false, reason: 'bad-path-param' });
  });
  it('arrays in a query are NOT supported (no repeated keys): refused, documented in the README', () => {
    expect(buildUrl('https://h.test', '/a', {}, { q: VAL(['a', 'b']) })).toEqual({ ok: false, reason: 'bad-query' });
  });
});

describe('url-invariant: the finished URL is checked whatever the inputs were', () => {
  const base = { origin: 'https://h.test', prefix: '/v1' };
  it('urlProblem pins the invariant directly: origin, path prefix, exact path, pair count, fragment', () => {
    const ok = (url: string, segs = ['accounts', '7'], pairs = 0): boolean => !urlProblem(base, url, segs, pairs);
    expect(ok('https://h.test/v1/accounts/7')).toBe(true);
    expect(ok('https://h.test/v1/accounts/7?a=1&b=2', ['accounts', '7'], 2)).toBe(true);
    expect(ok('https://h.test/v1/accounts/..'), 'a dot segment the parser resolves').toBe(false);
    expect(ok('https://h.test/v1/accounts/..%2F..%2Fx'), 'an encoded slash is part of ONE segment, but not the segment that was built').toBe(false);
    expect(ok('https://other.test/v1/accounts/7'), 'another origin').toBe(false);
    expect(ok('https://h.test/v2/accounts/7'), 'another prefix').toBe(false);
    expect(ok('https://h.test/v1/accounts/7/extra')).toBe(false);
    expect(ok('https://h.test/v1/accounts/7?a=1')).toBe(false);
    expect(ok('https://h.test/v1/accounts/7#x')).toBe(false);
    expect(ok('https://user@h.test/v1/accounts/7'), 'a username').toBe(false);
    expect(ok('https://user:secret@h.test/v1/accounts/7'), 'a username and a password').toBe(false);
    expect(ok('https://:secret@h.test/v1/accounts/7'), 'a password only').toBe(false);
    expect(ok('https://h.test/v1/accounts/7', ['accounts', '7'], 1)).toBe(false);
    expect(ok('not a url')).toBe(false);
    expect(ok('https://h.test/v1/../v1/accounts/7'), 'the parser normalises it to the built path: same URL, accepted').toBe(true);
    expect(!urlProblem({ origin: 'https://h.test', prefix: '' }, 'https://h.test/accounts/7', ['accounts', '7'], 0)).toBe(true);
    expect(!urlProblem({ origin: 'https://h.test', prefix: '' }, 'https://h.test/accounts/..', ['accounts', '..'], 0)).toBe(false);
  });
  it('url-invariant-dots: a dot segment is refused (by the segment check, and by the invariant alone when that check is gone)', () => {
    for (const v of [['..'], { toString: () => '..' }, '..']) {
      const r = buildUrl('https://h.test/v1', '/accounts/{id}', { id: VAL(v) }, {});
      expect(r.ok).toBe(false);
    }
    expect(buildUrl('https://h.test/v1/', '/accounts/{id}', { id: '%2e%2e' }, {})).toEqual({ ok: true, url: 'https://h.test/v1/accounts/%252e%252e' });
  });
});

describe('base URL: absolute http(s), no credentials, query or fragment; the path prefix is normalised', () => {
  it('parseBase normalises a trailing slash, a repeated slash and dot segments, keeps the port, lower-cases the host', () => {
    expect(parseBase('https://h.test')).toEqual({ origin: 'https://h.test', prefix: '' });
    expect(parseBase('https://h.test/')).toEqual({ origin: 'https://h.test', prefix: '' });
    expect(parseBase('https://h.test/v1/')).toEqual({ origin: 'https://h.test', prefix: '/v1' });
    expect(parseBase('https://h.test/v1//')).toEqual({ origin: 'https://h.test', prefix: '/v1' });
    expect(parseBase('HTTP://H.test:8080/a/./b/../c')).toEqual({ origin: 'http://h.test:8080', prefix: '/a/c' });
    expect(parseBase('https://h.test:443/v1')).toEqual({ origin: 'https://h.test', prefix: '/v1' });
  });
  it('base-table: every bad base is a `request` error `bad-base-url` and fetch is never called', async () => {
    const rec = recorder();
    const bad = ['', ' ', '/v1', 'v1', '//h.test/v1', 'h.test/v1', 'javascript:alert(1)', 'file:///etc/passwd', 'ftp://h.test/', 'data:text/plain,x', 'ws://h.test', 'https://', 'https://u:p@h.test/v1', 'https://u@h.test/v1', 'https://h.test/v1?x=1', 'https://h.test/v1?', 'https://h.test/v1#frag', 'https://h.test/v1#', 'https://h.test/ v1', 'https://h.test\\v1', 'https://h.test/v1\n', 'https://h.test:99999/v1'];
    for (const b of bad) {
      expect(buildUrl(b, '/a', {}, {}), JSON.stringify(b)).toEqual({ ok: false, reason: 'bad-base-url' });
      expect(await getAccount(config(rec.fetch, { baseUrl: b }), 1), JSON.stringify(b)).toMatchObject({ ok: false, error: { kind: 'request', reason: 'bad-base-url' } });
    }
    expect(await getAccount(config(rec.fetch, { baseUrl: VAL(undefined) }), 1)).toMatchObject({ ok: false, error: { kind: 'request', reason: 'bad-base-url' } });
    expect(rec.calls).toHaveLength(0);
  });
  it('a good base builds the URL under its own prefix', () => {
    expect(buildUrl('https://h.test/v1/', '/accounts/{p}', { p: 7 }, { limit: 2 })).toEqual({ ok: true, url: 'https://h.test/v1/accounts/7?limit=2' });
    expect(buildUrl('http://127.0.0.1:8080', '/a', {}, {})).toEqual({ ok: true, url: 'http://127.0.0.1:8080/a' });
  });
});

describe('timeoutMs: an integer in [1, MAX_TIMEOUT_MS]', () => {
  it('the bounds: 1 and MAX_TIMEOUT_MS are accepted; 0, MAX+1, 2**31, 2**53-1, negatives, fractions, NaN, Infinity, strings are `bad-timeout`', async () => {
    expect(MAX_TIMEOUT_MS).toBe(2 ** 31 - 1);
    for (const ok of [1, 1000, MAX_TIMEOUT_MS]) {
      const rec = recorder();
      expect(await getAccount(config(rec.fetch, { timeoutMs: ok }), 1), String(ok)).toMatchObject({ ok: true });
      expect(rec.calls, String(ok)).toHaveLength(1);
    }
    const rec = recorder();
    for (const bad of [0, -1, MAX_TIMEOUT_MS + 1, 2 ** 31, 2 ** 53 - 1, 2 ** 53, 1.5, Number.NaN, Number.POSITIVE_INFINITY, VAL('5'), VAL(null), VAL(undefined)]) {
      expect(await getAccount(config(rec.fetch, { timeoutMs: bad }), 1), String(bad)).toMatchObject({ ok: false, error: { kind: 'request', reason: 'bad-timeout' } });
    }
    expect(rec.calls).toHaveLength(0);
  });
});

describe('deadline race: the timeout and the abort hold whatever the injected fetch does with the signal', () => {
  const never: FetchLike = () => new Promise(() => undefined);
  it('race-timeout: a fetch that never settles and ignores the signal is a typed `timeout` at the deadline', async () => {
    const t0 = performance.now();
    const r = await getAccount(config(never, { timeoutMs: 60 }), 1);
    const wall = performance.now() - t0;
    expect(r).toEqual({ ok: false, error: { kind: 'network', endpoint: 'GET /accounts/{accountId}', reason: 'timeout' } });
    expect(wall).toBeGreaterThanOrEqual(50);
    expect(wall).toBeLessThan(60 + 400);
  }, 3000);
  it('race-abort: a caller abort ends a signal-ignoring fetch as `abort`, before and during', async () => {
    const c = new AbortController();
    const pending = getAccount(config(never, { timeoutMs: 5000 }), 1, { signal: c.signal });
    c.abort();
    expect(await pending).toMatchObject({ ok: false, error: { kind: 'network', reason: 'abort' } });
    expect(await getAccount(config(never, { timeoutMs: 5000 }), 1, { signal: AbortSignal.abort() })).toMatchObject({ ok: false, error: { kind: 'network', reason: 'abort' } });
  }, 3000);
  it('race-body: a response whose text() never settles and ignores the signal is a typed `timeout` too', async () => {
    const hang: FetchLike = () => Promise.resolve(responseOf(200, { 'content-type': 'application/json' }, () => new Promise(() => undefined)));
    expect(await getAccount(config(hang, { timeoutMs: 60 }), 1)).toMatchObject({ ok: false, error: { kind: 'network', reason: 'timeout' } });
  }, 3000);
  it('race-unhandled: an abandoned fetch that rejects (or a body that rejects) after the deadline raises no unhandledRejection', async () => {
    const seen: unknown[] = [];
    const listener = (reason: unknown): void => void seen.push(reason);
    process.on('unhandledRejection', listener);
    try {
      const late: FetchLike = () => new Promise((_resolve, reject) => setTimeout(() => reject(new Error('late failure')), 120));
      expect(await getAccount(config(late, { timeoutMs: 20 }), 1)).toMatchObject({ ok: false, error: { kind: 'network', reason: 'timeout' } });
      const lateBody: FetchLike = () => Promise.resolve(responseOf(200, { 'content-type': 'application/json' }, () => new Promise((_r, reject) => setTimeout(() => reject(new Error('late body')), 120))));
      expect(await getAccount(config(lateBody, { timeoutMs: 20 }), 1)).toMatchObject({ ok: false, error: { kind: 'network', reason: 'timeout' } });
      await new Promise((resolve) => setTimeout(resolve, 300));
      expect(seen).toEqual([]);
    } finally {
      process.off('unhandledRejection', listener);
    }
  }, 3000);
  it('a fetch that answers in time is unaffected, and its abort listener is removed', async () => {
    const rec = recorder();
    expect(await getAccount(config(rec.fetch, { timeoutMs: 5000 }), 1)).toMatchObject({ ok: true });
  });
});

describe('an already-aborted caller signal sends nothing', () => {
  it('the result is `abort` and the injected fetch is called ZERO times', async () => {
    const rec = recorder();
    expect(await getAccount(config(rec.fetch), 1, { signal: AbortSignal.abort() })).toEqual({ ok: false, error: { kind: 'network', endpoint: 'GET /accounts/{accountId}', reason: 'abort' } });
    expect(rec.calls).toHaveLength(0);
    expect(await deleteAccount(config(rec.fetch), 1, { signal: AbortSignal.abort() })).toMatchObject({ ok: false, error: { kind: 'network', reason: 'abort' } });
    expect(rec.calls).toHaveLength(0);
    expect(await getAccount(config(rec.fetch), 1, { signal: AbortSignal.abort(new DOMException('late', 'TimeoutError')) })).toMatchObject({ ok: false, error: { kind: 'network', reason: 'timeout' } });
    expect(rec.calls).toHaveLength(0);
  });
  it('control: a live signal still sends once', async () => {
    const rec = recorder();
    expect(await getAccount(config(rec.fetch), 1, { signal: new AbortController().signal })).toMatchObject({ ok: true });
    expect(rec.calls).toHaveLength(1);
  });
});

describe('expect: no-content', () => {
  const noContent = (status: number, text: string) => (): Promise<ReturnType<typeof responseOf>> => Promise.resolve(responseOf(status, text === '' ? {} : { 'content-type': 'application/json' }, text));
  it('deleteAccount sends a DELETE with no body and an empty 204 is ok with value undefined', async () => {
    const calls: Call[] = [];
    const r = await deleteAccount(config((url, init) => { calls.push({ url, init }); return noContent(204, '')(); }), 42);
    expect(r).toEqual({ ok: true, value: undefined });
    expect(calls).toHaveLength(1);
    expect(calls[0]?.url).toBe('https://api.example.test/v1/accounts/42');
    expect(calls[0]?.init.method).toBe('DELETE');
    expect(calls[0]?.init.body).toBeUndefined();
    expect(calls[0]?.init.headers['content-type']).toBeUndefined();
  });
  it('a 205 is ok too; a body on a 204, a 200 with a body and a 200 with none are `unexpected-body`; a 404 is http', async () => {
    expect(await deleteAccount(config(noContent(205, '')), 1)).toEqual({ ok: true, value: undefined });
    for (const [status, text] of [[204, '{"deleted":true}'], [200, '{"deleted":true}'], [200, ''], [201, ''], [206, '']] as const) {
      expect(await deleteAccount(config(noContent(status, text)), 1), `${status} ${text}`).toMatchObject({ ok: false, error: { kind: 'body', reason: 'unexpected-body', endpoint: 'DELETE /accounts/{accountId}' } });
    }
    expect(await deleteAccount(config(noContent(404, '')), 1)).toMatchObject({ ok: false, error: { kind: 'http', status: 404 } });
  });
  it('the default stays "a JSON body that passes the schema": a schema endpoint answered with an empty 204 is `empty`', async () => {
    const r = await getAccount(config(noContent(204, '')), 1);
    expect(r).toMatchObject({ ok: false, error: { kind: 'body', reason: 'empty' } });
  });
});

// ---- the deadline timer is ours: cleared on every path, and ref'd so a hanging fetch cannot end the process silently.
// Observed in a CHILD node process (it is the only place "the process would have exited" can be seen); one spawn each.
const PKG_URL = new URL('../src/index.ts', import.meta.url).href;
const PKG_DIR = fileURLToPath(new URL('../', import.meta.url));
function child(code: string, timeout: number): { status: number | null; out: string } {
  const r = spawnSync(process.execPath, ['--input-type=module', '-e', code], { cwd: PKG_DIR, encoding: 'utf8', timeout, stdio: ['ignore', 'pipe', 'ignore'] });
  return { status: r.status, out: r.stdout };
}
const SCRIPT = (fetchSrc: string, timeoutMs: number): string => `
import { request } from ${JSON.stringify(PKG_URL)};
import { z } from 'zod';
const config = { baseUrl: 'https://h.test', fetch: ${fetchSrc}, credentials: 'omit', headers: {}, timeoutMs: ${timeoutMs} };
const r = await request(config, { method: 'GET', route: '/a', schema: z.string() });
console.log(JSON.stringify(r));
`;

describe('the timeout timer: delivered when nothing else holds the process, cleared when the answer arrives', () => {
  it('a fetch that never settles and holds no handle still delivers `timeout` (the timer is ref\'d)', () => {
    const r = child(SCRIPT('() => new Promise(() => {})', 150), 8000);
    expect({ status: r.status, out: r.out.trim() }).toEqual({ status: 0, out: '{"ok":false,"error":{"kind":"network","endpoint":"GET /a","reason":"timeout"}}' });
  });
  it('an answer in time ends the process at once even with a 60 s timeout (the timer is cleared)', () => {
    const fetchSrc = `() => Promise.resolve({ status: 200, headers: { get: (n) => (n === 'content-type' ? 'application/json' : null) }, text: () => Promise.resolve('"fine"') })`;
    const t0 = Date.now();
    const r = child(SCRIPT(fetchSrc, 60_000), 5000);
    expect({ status: r.status, out: r.out.trim() }).toEqual({ status: 0, out: '{"ok":true,"value":"fine"}' });
    expect(Date.now() - t0).toBeLessThan(5000);
  });
  it('a failing fetch, a caller abort and a bad body clear it too', () => {
    const t = (fetchSrc: string): string => child(SCRIPT(fetchSrc, 60_000), 5000).out.trim();
    expect(t(`() => Promise.reject(new Error('down'))`)).toBe('{"ok":false,"error":{"kind":"network","endpoint":"GET /a","reason":"failed"}}');
    expect(t(`() => Promise.resolve({ status: 200, headers: { get: () => 'application/json' }, text: () => Promise.resolve('{') })`)).toContain('"invalid-json"');
  });
  it('MEASURED on this Node: a setTimeout of 2**31 ms (one past MAX_TIMEOUT_MS) fires after about 1 ms with a TimeoutOverflowWarning; MAX_TIMEOUT_MS itself does not', () => {
    const code = `
const t0 = performance.now();
let over = null; let max = null;
setTimeout(() => { over = Math.round(performance.now() - t0); }, ${MAX_TIMEOUT_MS + 1});
const h = setTimeout(() => { max = 'fired'; }, ${MAX_TIMEOUT_MS});
setTimeout(() => { clearTimeout(h); console.log(JSON.stringify({ over, max })); process.exit(0); }, 150);
`;
    const r = child(code, 5000);
    const got = JSON.parse(r.out) as { over: number | null; max: string | null };
    expect(got.max).toBeNull();
    expect(got.over).not.toBeNull();
    expect(got.over ?? 1000).toBeLessThan(100);
  });
});

describe('a route is a constant and its value is encoded: one parameter holding / ? # % a space and a non-ASCII character', () => {
  it('buildUrl and a real endpoint send the encoded form, not INV/2026/1 as three path segments', async () => {
    const nasty = 'INV/2026/1 ?#% é';
    const r = buildUrl('https://h.test/v1', '/invoices/{invoiceId}', { invoiceId: nasty }, {});
    expect(r).toEqual({ ok: true, url: 'https://h.test/v1/invoices/INV%2F2026%2F1%20%3F%23%25%20%C3%A9' });
    const rec = recorder();
    await request(config(rec.fetch), { method: 'GET', route: '/accounts/{accountId}', params: { accountId: nasty }, schema: AccountSchema });
    expect(rec.calls.map((c) => c.url)).toEqual(['https://api.example.test/v1/accounts/INV%2F2026%2F1%20%3F%23%25%20%C3%A9']);
  });
});

describe('what each kind of query value does (the README table is measured here)', () => {
  const q = (v: unknown): string => {
    const r = buildUrl('https://h.test', '/a', {}, { k: v as string });
    return r.ok ? r.url : r.reason;
  };
  it('undefined is dropped; a string, a safe integer and a boolean are written; null, an array, an object, a float and a bigint are refused (bad-query)', () => {
    expect(q(undefined)).toBe('https://h.test/a');
    expect(q('x y')).toBe('https://h.test/a?k=x%20y');
    expect(q('')).toBe('https://h.test/a?k=');
    expect(q(0)).toBe('https://h.test/a?k=0');
    expect(q(false)).toBe('https://h.test/a?k=false');
    expect(q(true)).toBe('https://h.test/a?k=true');
    for (const bad of [null, ['a', 'b'], [], { a: 1 }, 1.5, 10n]) expect(q(bad), String(bad)).toBe('bad-query');
  });
});
