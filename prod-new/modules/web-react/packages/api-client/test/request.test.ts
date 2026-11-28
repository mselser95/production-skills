// provenance: candidate; ttl: 2027-06-30; subject: the request wrapper builds encoded URLs, sends explicit headers and credentials, times out and reports network failures as typed errors
import { describe, expect, it } from 'vitest';
import { buildUrl, getAccount, listAccounts, renameAccount, request } from '../src/index.ts';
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
