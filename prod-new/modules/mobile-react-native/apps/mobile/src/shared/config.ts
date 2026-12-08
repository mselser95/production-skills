import { parseBase } from '@ds-scope/api-client';

/** The one validated place the app reads configuration. `index.ts` passes an object holding each variable read BY NAME (`process.env.EXPO_PUBLIC_API_BASE_URL`); tests pass a plain object. */
export interface AppConfig {
  readonly apiBaseUrl: string;
}

export type ConfigProblem = 'api-base-url-missing' | 'api-base-url-invalid' | 'api-base-url-insecure';
export type ConfigResult = { readonly ok: true; readonly value: AppConfig } | { readonly ok: false; readonly problem: ConfigProblem };

/** One request, from the first byte to the last, gives up after this long (milliseconds). */
export const REQUEST_TIMEOUT_MS = 10000;

const LOCAL_ORIGINS = ['http://localhost', 'http://127.0.0.1'];

export interface ConfigOptions {
  /**
   * Plain `http` to a local origin is accepted only when this is true (the entry passes `__DEV__`). A release build is stricter than the web
   * app on purpose: its native configuration refuses cleartext traffic (`app.json`), so an `http` address could never work there.
   */
  readonly allowLocalHttp: boolean;
}

/**
 * A missing, empty or malformed value is a problem, never a default: there is NO fallback URL, so a build without the variable cannot talk to
 * somebody else's server. The problem never echoes the value (it could be anything).
 */
export function readConfig(env: { readonly EXPO_PUBLIC_API_BASE_URL?: unknown }, options: ConfigOptions): ConfigResult {
  const raw = env.EXPO_PUBLIC_API_BASE_URL;
  if (typeof raw !== 'string' || raw.trim() === '') return { ok: false, problem: 'api-base-url-missing' };
  const base = parseBase(raw);
  if (base === null) return { ok: false, problem: 'api-base-url-invalid' };
  const local = options.allowLocalHttp && LOCAL_ORIGINS.some((origin) => base.origin === origin || base.origin.startsWith(`${origin}:`));
  if (!base.origin.startsWith('https:') && !local) return { ok: false, problem: 'api-base-url-insecure' };
  return { ok: true, value: { apiBaseUrl: raw } };
}
