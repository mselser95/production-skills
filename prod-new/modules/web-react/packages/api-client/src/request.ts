import type { z } from 'zod';
import type { ParseResult } from './errors.ts';
import { classifyAbort, parseNoContent, parseResponse } from './parse.ts';
import type { ResponseLike } from './parse.ts';
import { buildUrl } from './url.ts';
import type { PathParams, QueryParams } from './url.ts';

// The one typed wrapper around fetch. fetch is an INJECTED dependency (`config.fetch`), headers and credentials are
// passed explicitly: this package never reads a token from storage, a cookie or the environment.

export type HttpMethod = 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE';
export type JsonValue = string | number | boolean | null | readonly JsonValue[] | { readonly [key: string]: JsonValue };

export interface FetchInit {
  readonly method: HttpMethod;
  readonly headers: Readonly<Record<string, string>>;
  readonly credentials: 'omit' | 'same-origin' | 'include';
  readonly signal: AbortSignal;
  readonly body?: string;
}
export type FetchLike = (url: string, init: FetchInit) => Promise<ResponseLike>;

export interface ClientConfig {
  readonly baseUrl: string;
  readonly fetch: FetchLike;
  readonly credentials: 'omit' | 'same-origin' | 'include';
  /** Sent on every request (an auth header the caller decided to send); this package never looks one up. */
  readonly headers: Readonly<Record<string, string>>;
  /** An integer in `[1, MAX_TIMEOUT_MS]`, in milliseconds. */
  readonly timeoutMs: number;
}

interface CommonSpec {
  readonly method: HttpMethod;
  /** A constant route template such as `/accounts/{accountId}`. */
  readonly route: string;
  readonly params?: PathParams | undefined;
  readonly query?: QueryParams | undefined;
  readonly body?: JsonValue | undefined;
  readonly signal?: AbortSignal | undefined;
}

/** The default: the response is a JSON body that passes `schema`. */
export interface RequestSpec<S extends z.ZodType> extends CommonSpec {
  readonly schema: S;
  readonly expect?: 'json' | undefined;
  /** The ONE 2xx status that is a success (default 200; a create says 201): any other 2xx is an `http` error carrying that status. */
  readonly status?: number | undefined;
}

/**
 * An endpoint that returns no content (a DELETE answering 204): `{ ok: true, value: undefined }` only for a 204 / 205
 * with an empty body. There is no schema: a body, or any other 2xx, is a `body` error (`unexpected-body`).
 */
export interface NoContentSpec extends CommonSpec {
  readonly expect: 'no-content';
}

/** The largest delay a timer honours: a longer one is out of the range of `setTimeout` (see the README for what Node does then). */
export const MAX_TIMEOUT_MS = 2_147_483_647;

export function request(config: ClientConfig, spec: NoContentSpec): Promise<ParseResult<undefined>>;
export function request<S extends z.ZodType>(config: ClientConfig, spec: RequestSpec<S>): Promise<ParseResult<z.output<S>>>;
export async function request(config: ClientConfig, spec: NoContentSpec | RequestSpec<z.ZodType>): Promise<ParseResult<undefined> | ParseResult<z.output<z.ZodType>>> {
  const endpoint = `${spec.method} ${spec.route}`;
  type Result = ParseResult<undefined> | ParseResult<z.output<z.ZodType>>;
  try {
    if (!Number.isSafeInteger(config.timeoutMs) || config.timeoutMs < 1 || config.timeoutMs > MAX_TIMEOUT_MS) return { ok: false, error: { kind: 'request', endpoint, reason: 'bad-timeout' } };
    const built = buildUrl(config.baseUrl, spec.route, spec.params ?? {}, spec.query ?? {});
    if (!built.ok) return { ok: false, error: { kind: 'request', endpoint, reason: built.reason } };
    let body: string | undefined;
    if (spec.body !== undefined) {
      try {
        body = JSON.stringify(spec.body);
      } catch {
        return { ok: false, error: { kind: 'request', endpoint, reason: 'bad-body' } };
      }
    }
    // The deadline is OUR timer, cleared on every path below: `AbortSignal.timeout` cannot be cleared and is unref'd,
    // so a process waiting on nothing but the answer of a fetch that holds no handle would exit without a result.
    const deadlineSignal = new AbortController();
    const timer = setTimeout(() => deadlineSignal.abort(new DOMException('The operation timed out.', 'TimeoutError')), config.timeoutMs);
    const signal = spec.signal === undefined ? deadlineSignal.signal : AbortSignal.any([spec.signal, deadlineSignal.signal]);
    let onAbort: () => void = () => undefined;
    try {
      // An already-aborted caller signal: nothing is sent.
      if (signal.aborted) return { ok: false, error: { kind: 'network', endpoint, reason: classifyAbort(signal) ?? 'abort' } };
      const headers = { ...config.headers, accept: 'application/json', ...(body === undefined ? {} : { 'content-type': 'application/json' }) };
      const init: FetchInit = { method: spec.method, headers, credentials: config.credentials, signal, ...(body === undefined ? {} : { body }) };
      const url = built.url;
      // The exchange (fetch, then the body read) never rejects and is RACED against the deadline and the caller's abort:
      // the result is `network` / `timeout` or `abort` at that moment whatever the injected fetch (or a body read) does
      // with the signal. An abandoned exchange that settles later has nothing left to reject into: it catches its own.
      const exchange = async (): Promise<Result> => {
        try {
          let response: ResponseLike;
          try {
            response = await config.fetch(url, init);
          } catch {
            return { ok: false, error: { kind: 'network', endpoint, reason: classifyAbort(signal) ?? 'failed' } };
          }
          if (spec.expect === 'no-content') return await parseNoContent(response, { endpoint, signal });
          return await parseResponse(spec.schema, response, { endpoint, signal, expectStatus: spec.status ?? 200 });
        } catch {
          return { ok: false, error: { kind: 'request', endpoint, reason: 'unusable-input' } };
        }
      };
      const deadline = new Promise<Result>((resolve) => {
        onAbort = () => resolve({ ok: false, error: { kind: 'network', endpoint, reason: classifyAbort(signal) ?? 'abort' } });
        if (signal.aborted) onAbort();
        else signal.addEventListener('abort', onAbort, { once: true });
      });
      return await Promise.race([exchange(), deadline]);
    } finally {
      clearTimeout(timer);
      signal.removeEventListener('abort', onAbort);
    }
  } catch {
    return { ok: false, error: { kind: 'request', endpoint, reason: 'unusable-input' } };
  }
}
