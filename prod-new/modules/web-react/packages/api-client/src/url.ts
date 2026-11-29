import type { RequestReason } from './errors.ts';

// Path and query building. Every user-supplied piece is percent-encoded as ONE component: there is no string
// concatenation of an unencoded value into a URL anywhere. Three layers, each sufficient on its own for the
// invariant "the request stays under the base's origin and path prefix":
//   1. `scalar()` converts ONLY what its `typeof` names (string, safe integer, boolean): an array, an object, a
//      `null`, a symbol or a bigint is refused BEFORE any conversion can stringify it, so no `toString` or
//      `Symbol.toPrimitive` of a caller's object ever runs;
//   2. the empty and dot-segment checks run on the FINAL text of each segment;
//   3. `urlProblem()` parses the finished URL and compares it with what was built, so a future conversion bug
//      cannot escape either.

export type PathParams = Readonly<Record<string, string | number>>;
/** A query value is a scalar. An array is NOT supported (no repeated keys): it is refused as `bad-query`. */
export type QueryParams = Readonly<Record<string, string | number | boolean | undefined>>;
export type UrlResult = { readonly ok: true; readonly url: string } | { readonly ok: false; readonly reason: RequestReason };

const PLACEHOLDER = /^\{([A-Za-z][A-Za-z0-9]*)\}$/;
const STATIC_SEGMENT = /^[A-Za-z0-9._~-]+$/;
const BASE_FORBIDDEN = /[\\\s\u0000-\u001f\u007f?#]/;

/**
 * The text of a string, a safe integer or a boolean, else null. A bigint is refused (a path or query parameter is an
 * id or a flag here; a caller with a bigint id converts it explicitly and says so). `-0` is refused: it would print
 * as `0` and hide a sign error.
 */
function scalar(value: string | number | boolean): string | null {
  if (typeof value === 'string') return value;
  if (typeof value === 'boolean') return value ? 'true' : 'false';
  if (typeof value === 'number') return Number.isSafeInteger(value) && !Object.is(value, -0) ? `${value}` : null;
  return null;
}

export interface Base {
  readonly origin: string;
  /** The base's path with no trailing slash: '' for the root, '/v1' for `https://h/v1/`. */
  readonly prefix: string;
}

/** An absolute http(s) base with no credentials, query or fragment, or null. The path is normalised by the URL parser. */
export function parseBase(baseUrl: string): Base | null {
  if (typeof baseUrl !== 'string' || BASE_FORBIDDEN.test(baseUrl)) return null;
  try {
    const u = new URL(baseUrl);
    if (u.protocol !== 'https:' && u.protocol !== 'http:') return null;
    if (u.host === '' || u.username !== '' || u.password !== '' || u.search !== '' || u.hash !== '') return null;
    return { origin: u.origin, prefix: u.pathname.replace(/\/+$/, '') };
  } catch {
    return null;
  }
}

/**
 * True when `url` is NOT exactly what was meant: another origin, a path that is not `prefix` + the encoded segments
 * (a `..` that the URL parser resolved, for one), a query whose number of pairs differs from the built one (the text is
 * not compared: the parser re-encodes a few query characters), a fragment, or a username / password.
 */
export function urlProblem(base: Base, url: string, segments: readonly string[], pairCount: number): boolean {
  try {
    const u = new URL(url);
    const path = `${base.prefix}/${segments.join('/')}`;
    return u.origin !== base.origin || !u.pathname.startsWith(`${base.prefix}/`) || u.pathname !== path || u.searchParams.size !== pairCount || u.hash !== '' || u.username !== '' || u.password !== '';
  } catch {
    return true;
  }
}

export function buildUrl(baseUrl: string, route: string, params: PathParams, query: QueryParams): UrlResult {
  const base = parseBase(baseUrl);
  if (base === null) return { ok: false, reason: 'bad-base-url' };
  if (!route.startsWith('/')) return { ok: false, reason: 'bad-route' };
  const used = new Set<string>();
  const segments: string[] = [];
  for (const seg of route.slice(1).split('/')) {
    const holder = PLACEHOLDER.exec(seg);
    if (holder === null) {
      if (!STATIC_SEGMENT.test(seg) || seg === '.' || seg === '..') return { ok: false, reason: 'bad-route' };
      segments.push(seg);
      continue;
    }
    const name = holder[1] ?? '';
    const value = Object.prototype.hasOwnProperty.call(params, name) ? params[name] : undefined;
    if (value === undefined) return { ok: false, reason: 'missing-path-param' };
    const text = scalar(value);
    if (text === null || text === '' || text === '.' || text === '..') return { ok: false, reason: 'bad-path-param' };
    used.add(name);
    try {
      const encoded = encodeURIComponent(text);
      segments.push(encoded);
    } catch {
      return { ok: false, reason: 'bad-path-param' };
    }
  }
  if (Object.keys(params).some((k) => !used.has(k))) return { ok: false, reason: 'unused-path-param' };
  const pairs: string[] = [];
  try {
    for (const [key, value] of Object.entries(query)) {
      if (value === undefined) continue;
      const text = scalar(value);
      if (text === null || key === '') return { ok: false, reason: 'bad-query' };
      pairs.push(`${encodeURIComponent(key)}=${encodeURIComponent(text)}`);
    }
  } catch {
    return { ok: false, reason: 'bad-query' };
  }
  const search = pairs.length === 0 ? '' : `?${pairs.join('&')}`;
  const url = `${base.origin}${base.prefix}/${segments.join('/')}${search}`;
  if (urlProblem(base, url, segments, pairs.length)) return { ok: false, reason: 'url-escaped' };
  return { ok: true, url };
}
