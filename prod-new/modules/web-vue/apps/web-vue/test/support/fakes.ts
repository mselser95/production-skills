import type { Account, ApiError, ParseResult } from '@ds-scope/api-client';
import type { Source } from '../../src/source.ts';

/** The shape of the api-client's account-get.200 fixture (a decimal STRING with trailing zeros, a currency code). */
export const ACCOUNT: Account = {
  id: 4821,
  displayName: 'Operating account',
  balance: { amount: '1234567.8900', currency: 'EUR' },
  updatedAt: '2026-11-24T09:14:06.512Z',
};

const ENDPOINT = 'GET /accounts/{accountId}';
export const NETWORK: ApiError = { kind: 'network', endpoint: ENDPOINT, reason: 'failed' };
export const TIMEOUT: ApiError = { kind: 'network', endpoint: ENDPOINT, reason: 'timeout' };
export const SCHEMA: ApiError = { kind: 'schema', endpoint: ENDPOINT, requestId: 'req-1', issues: [{ path: '$.balance.amount', code: 'format' }] };
export const http = (status: number): ApiError => ({ kind: 'http', endpoint: ENDPOINT, requestId: 'req-1', status });

export const ok = <T>(value: T): ParseResult<T> => ({ ok: true, value });
export const fail = (error: ApiError): ParseResult<never> => ({ ok: false, error });

/** One call of a fake endpoint, held open: the test decides when and how it ends. Nothing here touches a network. */
export interface Pending<T> {
  readonly id: number;
  readonly signal: AbortSignal;
  readonly resolve: (result: ParseResult<T>) => void;
  readonly reject: (reason: unknown) => void;
}

export function controllable<T>(): { readonly fetcher: (signal: AbortSignal) => Promise<ParseResult<T>>; readonly calls: Pending<T>[] } {
  const calls: Pending<T>[] = [];
  return {
    calls,
    fetcher: (signal) => new Promise((resolve, reject) => void calls.push({ id: 0, signal, resolve, reject })),
  };
}

/** A fake `Source`: every `getAccount` call is recorded with its id and held open. */
export function fakeSource(): {
  readonly source: Source;
  readonly calls: Pending<Account>[];
} {
  const calls: Pending<Account>[] = [];
  const source: Source = {
    getAccount: (id, signal) => new Promise((resolve, reject) => void calls.push({ id, signal, resolve, reject })),
  };
  return {
    source,
    calls,
  };
}
