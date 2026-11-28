import type { RequestReason } from './errors.ts';

// Path and query building. Every user-supplied piece is percent-encoded as ONE component: there is no string
// concatenation of an unencoded value into a URL anywhere.

export type PathParams = Readonly<Record<string, string | number>>;
export type QueryParams = Readonly<Record<string, string | number | boolean | undefined>>;
export type UrlResult = { readonly ok: true; readonly url: string } | { readonly ok: false; readonly reason: RequestReason };

const PLACEHOLDER = /^\{([A-Za-z][A-Za-z0-9]*)\}$/;
const STATIC_SEGMENT = /^[A-Za-z0-9._~-]+$/;

function scalar(value: string | number | boolean): string | null {
  if (typeof value === 'number') return Number.isSafeInteger(value) ? `${value}` : null;
  return typeof value === 'boolean' ? (value ? 'true' : 'false') : value;
}

export function buildUrl(baseUrl: string, route: string, params: PathParams, query: QueryParams): UrlResult {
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
  const base = baseUrl.replace(/\/+$/, '');
  return { ok: true, url: `${base}/${segments.join('/')}${pairs.length === 0 ? '' : `?${pairs.join('&')}`}` };
}
