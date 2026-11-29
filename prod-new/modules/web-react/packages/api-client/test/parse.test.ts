// provenance: candidate; ttl: 2027-06-30; subject: parseResponse is the one reader of a response body and returns a typed result for everything a server or the network can do
import { describe, expect, it } from 'vitest';
import { z } from 'zod';
import { AccountSchema, parseResponse } from '../src/index.ts';
import type { ApiError, ResponseLike } from '../src/index.ts';
import { GOOD_ACCOUNT, bodyTextOf, jsonResponse, loadFixture, responseOf, responseOfFixture } from './helpers.ts';

const ctx = { endpoint: 'GET /accounts/{accountId}' };

async function errorOf(res: ResponseLike): Promise<ApiError> {
  const r = await parseResponse(AccountSchema, res, ctx);
  if (r.ok) throw new Error('expected an error result');
  return r.error;
}

describe('a good response', () => {
  it('parses to the schema value and keeps decimals, ids and timestamps exactly as sent', async () => {
    const r = await parseResponse(AccountSchema, responseOfFixture(loadFixture('account-get.200.json')), ctx);
    expect(r).toEqual({ ok: true, value: loadFixture('account-get.200.json').body });
    if (r.ok) {
      expect(typeof r.value.balance.amount).toBe('string');
      expect(r.value.balance.amount).toBe('1234567.8900');
      expect(typeof r.value.updatedAt).toBe('string');
    }
  });

  it('accepts a structured JSON media type and ignores the case and parameters of the content type', async () => {
    for (const ct of ['application/json', 'Application/JSON; charset=UTF-8', 'application/problem+json', ' application/vnd.api+json ;x=y']) {
      const r = await parseResponse(AccountSchema, responseOf(200, { 'content-type': ct }, JSON.stringify(GOOD_ACCOUNT)), ctx);
      expect(r.ok, ct).toBe(true);
    }
  });

  it('accepts a real fetch Response (structural type check and runtime)', async () => {
    const res = new Response(JSON.stringify(GOOD_ACCOUNT), { status: 200, headers: { 'content-type': 'application/json', 'x-request-id': 'req-real' } });
    const r = await parseResponse(AccountSchema, res, ctx);
    expect(r.ok).toBe(true);
  });
});

describe('a non-2xx response is an HttpError and its body is never read as data', () => {
  it('reports status, endpoint and the request id, and does not touch the body', async () => {
    let touched = false;
    const res = responseOf(503, { 'content-type': 'application/json', 'x-request-id': 'req-abc' }, () => {
      touched = true;
      return Promise.resolve(JSON.stringify(GOOD_ACCOUNT));
    });
    expect(await errorOf(res)).toEqual({ kind: 'http', endpoint: ctx.endpoint, requestId: 'req-abc', status: 503 });
    expect(touched).toBe(false);
  });

  it('treats 1xx, 3xx, 4xx and 5xx alike, even when the body would satisfy the schema', async () => {
    for (const status of [100, 199, 300, 304, 400, 401, 404, 418, 500, 599]) {
      const e = await errorOf(responseOf(status, { 'content-type': 'application/json' }, JSON.stringify(GOOD_ACCOUNT)));
      expect(e.kind, String(status)).toBe('http');
    }
  });

  it('a nonsense status becomes an HttpError, not an exception', async () => {
    for (const status of [Number.NaN, 200.5, Number.POSITIVE_INFINITY]) {
      const e = await errorOf(responseOf(status, { 'content-type': 'application/json' }, '{}'));
      expect(e).toMatchObject({ kind: 'http', status: 0 });
    }
  });

  it('a gateway HTML page with a 502 is an HttpError, not a body error', async () => {
    const f = loadFixture('account-get.502.json');
    expect(await errorOf(responseOfFixture(f))).toMatchObject({ kind: 'http', status: 502, requestId: 'req-a14c6d03e7b2' });
  });
});

describe('a 2xx response whose body is unusable is a BodyError', () => {
  const json = { 'content-type': 'application/json' };
  it('wrong or missing content type', async () => {
    for (const ct of ['text/html', 'text/plain', 'application/xml', 'application/jsonp', 'text/json', 'application/json-seq', 'application/x-json']) {
      expect(await errorOf(responseOf(200, { 'content-type': ct }, JSON.stringify(GOOD_ACCOUNT))), ct).toMatchObject({ kind: 'body', reason: 'content-type' });
    }
    expect(await errorOf(responseOf(200, {}, JSON.stringify(GOOD_ACCOUNT)))).toMatchObject({ kind: 'body', reason: 'content-type' });
  });
  it('an HTML page served with a 200', async () => {
    expect(await errorOf(responseOf(200, { 'content-type': 'text/html' }, '<html></html>'))).toMatchObject({ kind: 'body', reason: 'content-type' });
  });
  it('an empty body, a 204 and a 205', async () => {
    expect(await errorOf(responseOf(200, json, ''))).toMatchObject({ kind: 'body', reason: 'empty' });
    expect(await errorOf(responseOf(200, json, ' \n '))).toMatchObject({ kind: 'body', reason: 'empty' });
    expect(await errorOf(responseOf(204, json, ''))).toMatchObject({ kind: 'body', reason: 'empty' });
    expect(await errorOf(responseOf(205, {}, ''))).toMatchObject({ kind: 'body', reason: 'empty' });
  });
  it('truncated and garbage JSON', async () => {
    const full = JSON.stringify(GOOD_ACCOUNT);
    for (const text of [full.slice(0, full.length - 1), full.slice(0, 10), '{', 'not json', "{'id':1}", 'undefined', '{"id":1,}']) {
      expect(await errorOf(responseOf(200, json, text)), text).toMatchObject({ kind: 'body', reason: 'invalid-json' });
    }
  });
  it('a body stream that breaks mid-read, with no abort signal', async () => {
    const res = responseOf(200, json, () => Promise.reject(new TypeError('terminated')));
    expect(await errorOf(res)).toMatchObject({ kind: 'body', reason: 'read-failed' });
  });
  it('a body read that dies because the request was aborted or timed out is a NetworkError', async () => {
    const aborted = new AbortController();
    aborted.abort();
    const res = responseOf(200, json, () => Promise.reject(new Error('aborted')));
    expect(await errorOf2(res, aborted.signal)).toMatchObject({ kind: 'network', reason: 'abort' });
    expect(await errorOf2(res, AbortSignal.abort(new DOMException('t', 'TimeoutError')))).toMatchObject({ kind: 'network', reason: 'timeout' });
  });
});

async function errorOf2(res: ResponseLike, signal: AbortSignal): Promise<ApiError> {
  const r = await parseResponse(AccountSchema, res, { endpoint: ctx.endpoint, signal });
  if (r.ok) throw new Error('expected an error result');
  return r.error;
}

describe('a body that is JSON but not the expected shape is a SchemaError', () => {
  it('names the failing path and the request id', async () => {
    const e = await errorOf(jsonResponse({ ...(GOOD_ACCOUNT as object), id: '7' }, 'req-xyz'));
    expect(e).toEqual({ kind: 'schema', endpoint: ctx.endpoint, requestId: 'req-xyz', issues: [{ path: '$.id', code: 'type' }] });
  });
  it('a request id that is not a plain token is dropped (it is logged)', async () => {
    for (const bad of ['has space', 'a'.repeat(129), 'x‮y', '', 'a/b']) {
      const e = await errorOf(responseOf(200, { 'content-type': 'application/json', 'x-request-id': bad }, '{}'));
      expect(e, bad).toMatchObject({ kind: 'schema', requestId: null });
    }
  });
  it('lists at most twenty issues', async () => {
    const wide = z.strictObject(Object.fromEntries(Array.from({ length: 30 }, (_, i) => [`f${i}`, z.string()])));
    const r = await parseResponse(wide, jsonResponse({}), ctx);
    expect(r.ok === false && r.error.kind === 'schema' && r.error.issues.length).toBe(20);
  });
  it('JSON that is not an object at all: a bare number, null, an array, a string', async () => {
    for (const v of [1, null, [], 'x', true]) {
      expect(await errorOf(jsonResponse(v)), JSON.stringify(v)).toMatchObject({ kind: 'schema', issues: [{ path: '$', code: 'type' }] });
    }
  });
});

describe('errors hold no response values', () => {
  const SENTINEL = 'SENTINEL-personal-data-9137';
  it('no kind of error repeats a value that came from the body or a rejected header', async () => {
    const bad = { id: SENTINEL, displayName: 7, balance: { amount: SENTINEL, currency: SENTINEL, [SENTINEL]: SENTINEL }, updatedAt: SENTINEL, [SENTINEL]: SENTINEL };
    const hdr = { 'content-type': 'application/json', 'x-request-id': `${SENTINEL} spaced` };
    const cases: ResponseLike[] = [
      responseOf(200, hdr, JSON.stringify(bad)),
      responseOf(500, hdr, JSON.stringify(bad)),
      responseOf(200, { ...hdr, 'content-type': `text/html; ${SENTINEL}` }, JSON.stringify(bad)),
      responseOf(200, hdr, JSON.stringify(bad).slice(0, 40)),
      responseOf(200, hdr, () => Promise.reject(new Error(SENTINEL))),
      responseOf(200, hdr, SENTINEL),
    ];
    for (const res of cases) {
      const text = JSON.stringify(await errorOf(res));
      expect(text).not.toContain('SENTINEL');
      expect(text).not.toContain('personal');
    }
  });
  it('a schema error from a bad fixture variant holds only paths and codes (hold no response values)', async () => {
    const e = await errorOf(jsonResponse({ ...(GOOD_ACCOUNT as object), displayName: SENTINEL, extra: SENTINEL }));
    expect(Object.keys(e).sort()).toEqual(['endpoint', 'issues', 'kind', 'requestId']);
    expect(JSON.stringify(e)).not.toContain('SENTINEL');
  });
});

describe('parseResponse never throws and never returns a value that failed the schema', () => {
  it('a hostile response object: throwing getters and methods become a typed result', async () => {
    const hostile: ResponseLike = {
      get status(): number {
        throw new Error('boom');
      },
      headers: { get: () => { throw new Error('boom'); } },
      text: () => { throw new Error('boom'); },
    };
    const r = await parseResponse(AccountSchema, hostile, ctx);
    expect(r.ok).toBe(false);
  });
  it('a text() that returns a non-string or throws synchronously', async () => {
    const odd: ResponseLike = { status: 200, headers: { get: (n: string) => (n === 'content-type' ? 'application/json' : null) }, text: () => Promise.resolve(Number('1') as never) };
    expect((await parseResponse(AccountSchema, odd, ctx)).ok).toBe(false);
    const sync: ResponseLike = { status: 200, headers: odd.headers, text: () => { throw new Error('sync'); } };
    expect(await parseResponse(AccountSchema, sync, ctx)).toMatchObject({ ok: false, error: { kind: 'body', reason: 'read-failed' } });
  });
  it('a schema failure never yields ok: true, whatever the body', async () => {
    const r = await parseResponse(AccountSchema, jsonResponse({ id: 1 }), ctx);
    expect(r.ok).toBe(false);
    expect('value' in r).toBe(false);
  });
  it('the fixture bodies round trip through bodyTextOf (helper control)', () => {
    expect(JSON.parse(bodyTextOf(loadFixture('account-get.200.json')))).toEqual(loadFixture('account-get.200.json').body);
  });
});
