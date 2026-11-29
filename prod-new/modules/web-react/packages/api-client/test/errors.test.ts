// provenance: candidate; ttl: 2027-06-30; subject: the error kinds are distinct and exhaustive: a switch over `kind` is proven complete by the compiler, and each kind has a UI view
import { describe, expect, expectTypeOf, it } from 'vitest';
import { describeError } from '../src/index.ts';
import type { ApiError, ApiErrorKind, ParseResult } from '../src/index.ts';

function assertNever(x: never): never {
  throw new Error(`unhandled error kind: ${JSON.stringify(x)}`);
}

/** The exhaustive switch the spec asks for: add a kind to ApiError and this stops compiling (pnpm typecheck). */
function label(e: ApiError): string {
  switch (e.kind) {
    case 'schema': return `schema:${e.issues.length}`;
    case 'http': return `http:${e.status}`;
    case 'network': return `network:${e.reason}`;
    case 'body': return `body:${e.reason}`;
    case 'request': return `request:${e.reason}`;
    default: return assertNever(e);
  }
}

const SAMPLES: ApiError[] = [
  { kind: 'schema', endpoint: 'GET /a', requestId: null, issues: [{ path: '$.id', code: 'type' }] },
  { kind: 'http', endpoint: 'GET /a', requestId: 'r', status: 500 },
  { kind: 'network', endpoint: 'GET /a', reason: 'timeout' },
  { kind: 'body', endpoint: 'GET /a', requestId: null, reason: 'invalid-json' },
  { kind: 'request', endpoint: 'GET /a', reason: 'bad-route' },
];

describe('error kinds', () => {
  it('the compile-time table names every kind exactly once (a new kind fails typecheck here)', () => {
    const table: Record<ApiErrorKind, true> = { schema: true, http: true, network: true, body: true, request: true };
    expect(Object.keys(table).sort()).toEqual(SAMPLES.map((s) => s.kind).sort());
    expect(new Set(SAMPLES.map((s) => s.kind)).size).toBe(SAMPLES.length);
  });
  it('the exhaustive switch labels each kind', () => {
    expect(SAMPLES.map(label)).toEqual(['schema:1', 'http:500', 'network:timeout', 'body:invalid-json', 'request:bad-route']);
  });
  it('a result is a discriminated union and no value type is any or unknown', () => {
    expectTypeOf<ParseResult<string>>().toEqualTypeOf<{ readonly ok: true; readonly value: string } | { readonly ok: false; readonly error: ApiError }>();
    expectTypeOf<ParseResult<string>>().not.toBeAny();
    expectTypeOf<ApiError>().not.toBeAny();
    expectTypeOf<ApiError>().not.toBeUnknown();
  });
});

describe('what a UI shows', () => {
  it('every kind has a view, and unexpected data is never retryable by itself', () => {
    expect(SAMPLES.map((s) => describeError(s).view)).toEqual(['unexpected-data', 'server-unavailable', 'timeout', 'unexpected-data', 'bug']);
    expect(describeError(SAMPLES[0] as ApiError).retryable).toBe(false);
  });
  it('http statuses map to the right view', () => {
    const view = (status: number): string => describeError({ kind: 'http', endpoint: 'e', requestId: null, status }).view;
    expect([401, 403, 404, 400, 409, 429, 500, 503].map(view)).toEqual(['sign-in', 'forbidden', 'not-found', 'rejected', 'rejected', 'server-unavailable', 'server-unavailable', 'server-unavailable']);
  });
  it('network reasons and a broken body stream', () => {
    const net = (reason: 'abort' | 'timeout' | 'failed'): string => describeError({ kind: 'network', endpoint: 'e', reason }).view;
    expect(['abort', 'timeout', 'failed'].map((r) => net(r as 'abort'))).toEqual(['cancelled', 'timeout', 'offline']);
    expect(describeError({ kind: 'body', endpoint: 'e', requestId: null, reason: 'read-failed' }).retryable).toBe(true);
    expect(describeError({ kind: 'body', endpoint: 'e', requestId: null, reason: 'content-type' }).retryable).toBe(false);
  });
});
