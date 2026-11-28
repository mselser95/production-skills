import type { ParseResult } from './errors.ts';
import { request } from './request.ts';
import type { ClientConfig } from './request.ts';
import { AccountPageSchema, AccountSchema } from './schemas/index.ts';
import type { Account, PageOf } from './schemas/index.ts';

// The example endpoints. Adding one: a schema in src/schemas/ (none for a no-content endpoint), a fixture in fixtures/, one line in
// test/support/targets.ts's TARGETS table (the bad variants are generated), and a function here whose whole body is `return request(...)`
// (rule `endpoint-shape`), then a row in test/endpoints.test.ts.

export interface CallOptions {
  readonly signal?: AbortSignal | undefined;
}

export function getAccount(config: ClientConfig, id: number, options: CallOptions = {}): Promise<ParseResult<Account>> {
  return request(config, { method: 'GET', route: '/accounts/{accountId}', params: { accountId: id }, schema: AccountSchema, signal: options.signal });
}

export function listAccounts(config: ClientConfig, query: { readonly limit: number; readonly cursor?: string | undefined }, options: CallOptions = {}): Promise<ParseResult<PageOf<Account>>> {
  return request(config, { method: 'GET', route: '/accounts', query: { limit: query.limit, cursor: query.cursor }, schema: AccountPageSchema, signal: options.signal });
}

export function renameAccount(config: ClientConfig, id: number, displayName: string, options: CallOptions = {}): Promise<ParseResult<Account>> {
  return request(config, { method: 'PATCH', route: '/accounts/{accountId}', params: { accountId: id }, body: { displayName }, schema: AccountSchema, signal: options.signal });
}

/** An endpoint with no content: a 204 / 205 with an empty body is `{ ok: true, value: undefined }`, anything else an error. */
export function deleteAccount(config: ClientConfig, id: number, options: CallOptions = {}): Promise<ParseResult<undefined>> {
  return request(config, { method: 'DELETE', route: '/accounts/{accountId}', params: { accountId: id }, expect: 'no-content', signal: options.signal });
}
