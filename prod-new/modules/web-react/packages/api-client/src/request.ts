import type { z } from 'zod';
import type { ParseResult } from './errors.ts';
import { classifyAbort, parseResponse } from './parse.ts';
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

export interface RequestSpec<S extends z.ZodType> {
  readonly method: HttpMethod;
  /** A constant route template such as `/accounts/{accountId}`. */
  readonly route: string;
  readonly params?: PathParams | undefined;
  readonly query?: QueryParams | undefined;
  readonly body?: JsonValue | undefined;
  readonly schema: S;
  readonly signal?: AbortSignal | undefined;
}

/** The largest delay a timer honours: Node fires a longer one after 1 ms, so a "long" timeout would be an instant one. */
export const MAX_TIMEOUT_MS = 2_147_483_647;

export async function request<S extends z.ZodType>(config: ClientConfig, spec: RequestSpec<S>): Promise<ParseResult<z.output<S>>> {
  const endpoint = `${spec.method} ${spec.route}`;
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
    const timeout = AbortSignal.timeout(config.timeoutMs);
    const signal = spec.signal === undefined ? timeout : AbortSignal.any([spec.signal, timeout]);
    const headers = { ...config.headers, accept: 'application/json', ...(body === undefined ? {} : { 'content-type': 'application/json' }) };
    const init: FetchInit = { method: spec.method, headers, credentials: config.credentials, signal, ...(body === undefined ? {} : { body }) };
    const url = built.url;
    // The exchange (fetch, then the body read) never rejects and is RACED against the deadline and the caller's abort:
    // the result is `network` / `timeout` or `abort` at that moment whatever the injected fetch (or a body read) does
    // with the signal. An abandoned exchange that settles later has nothing left to reject into: it catches its own.
    const exchange = async (): Promise<ParseResult<z.output<S>>> => {
      try {
        let response: ResponseLike;
        try {
          response = await config.fetch(url, init);
        } catch {
          return { ok: false, error: { kind: 'network', endpoint, reason: classifyAbort(signal) ?? 'failed' } };
        }
        return await parseResponse(spec.schema, response, { endpoint, signal });
      } catch {
        return { ok: false, error: { kind: 'request', endpoint, reason: 'unusable-input' } };
      }
    };
    let onAbort: () => void = () => undefined;
    const deadline = new Promise<ParseResult<z.output<S>>>((resolve) => {
      onAbort = () => resolve({ ok: false, error: { kind: 'network', endpoint, reason: classifyAbort(signal) ?? 'abort' } });
      if (signal.aborted) onAbort();
      else signal.addEventListener('abort', onAbort, { once: true });
    });
    try {
      return await Promise.race([exchange(), deadline]);
    } finally {
      signal.removeEventListener('abort', onAbort);
    }
  } catch {
    return { ok: false, error: { kind: 'request', endpoint, reason: 'unusable-input' } };
  }
}
