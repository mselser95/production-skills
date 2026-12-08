import { getAccount } from '@ds-scope/api-client';
import type { ClientConfig } from '@ds-scope/api-client';
import { REQUEST_TIMEOUT_MS } from './config.ts';
import type { AppConfig } from './config.ts';
import type { Source } from './source.ts';

/**
 * The default wiring: the ONE file that names an endpoint function and hands the browser's `fetch` to the client. The client
 * takes `fetch` as an injected dependency; this file passes a REFERENCE (`globalThis.fetch.bind(globalThis)`), it never calls it.
 * The guard allows that one member read here and nowhere else. Tests never import this file: they pass a fake `Source`.
 * No credentials, no token, no cookie: this slice has no sign-in.
 */
export function createSource(config: AppConfig): Source {
  const client: ClientConfig = {
    baseUrl: config.apiBaseUrl,
    fetch: globalThis.fetch.bind(globalThis),
    credentials: 'omit',
    headers: {},
    timeoutMs: REQUEST_TIMEOUT_MS,
  };
  return {
    getAccount: (id, signal) => getAccount(client, id, { signal }),
  };
}
