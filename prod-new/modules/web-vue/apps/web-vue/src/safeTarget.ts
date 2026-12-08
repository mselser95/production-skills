/**
 * The ONE place a string that did not come from this source file becomes a navigation target (`location`, `window.open`, a router push, a bound
 * `href`, `src`, `action` or `formaction`). Every navigation sink in app code takes the result of this function and nothing else: the guard rule
 * `navigation-sink` and ESLint refuse a sink fed any other expression, so an untrusted string cannot reach one unchecked.
 *
 * Returns the target to use, or `null` (the caller shows nothing and does not navigate). Accepted, and nothing else:
 *  - an in-app path: one leading `/`, then anything but a second `/` or a backslash (`//evil` and `/\evil` are protocol-relative to a browser);
 *  - `mailto:` followed by an address part with no space;
 *  - an absolute `https:` URL whose origin is in `options.origins` (the caller's allow-list of exact origins, `https://api.example.test`); no credentials.
 * Refused whatever the case or spelling: `javascript:`, `data:`, `vbscript:`, `blob:`, `file:`, any other scheme, protocol-relative forms, a backslash
 * anywhere, a control character or a space anywhere (leading or inside: browsers strip tab, CR and LF inside a scheme, so `java\tscript:` is `javascript:`),
 * and any form that DECODES (percent-decoding, repeated up to three times) to one of those.
 */
export interface SafeTargetOptions {
  /** Exact origins (`https://host[:port]`, no path) an absolute `https:` target may have. Empty or absent: no absolute `https:` target is accepted. */
  readonly origins?: readonly string[];
}

// C0 controls, space, DEL and the C1 range, plus the Unicode line separators: none belongs in a target, and the browser would drop or reinterpret some.
const FORBIDDEN = /[\x00-\x20\x7f-\x9f\xa0\u{2028}\u{2029}\u{feff}]/u;
// A DECODED form may hold a space (a legitimate `/a%20b`), but no control character: `%0a`, `%09` and `%00` are refused.
const FORBIDDEN_DECODED = /[\x00-\x1f\x7f-\x9f\u{2028}\u{2029}\u{feff}]/u;
const MAX_DECODES = 3;

/** Every form the input takes after 0 to MAX_DECODES rounds of percent-decoding; `null` when a round cannot decode (a lone `%` is kept as text, a malformed escape ends the decoding). */
function decodings(input: string): string[] {
  const out = [input];
  let current = input;
  for (let i = 0; i < MAX_DECODES; i += 1) {
    let next: string;
    try {
      next = decodeURIComponent(current);
    } catch {
      break;
    }
    if (next === current) break;
    out.push(next);
    current = next;
  }
  return out;
}

export function safeTarget(raw: unknown, options: SafeTargetOptions = {}): string | null {
  if (typeof raw !== 'string' || raw === '' || raw.length > 2048) return null;
  for (const form of decodings(raw)) {
    if ((form === raw ? FORBIDDEN : FORBIDDEN_DECODED).test(form) || form.includes('\\')) return null;
    // After decoding, a form that is protocol-relative, or that names a scheme outside the allow-list, is refused even when the raw text hid it.
    if (form.startsWith('//')) return null;
    const scheme = /^([A-Za-z][A-Za-z0-9+.-]*):/.exec(form);
    if (scheme !== null && form !== raw) {
      const name = (scheme[1] ?? '').toLowerCase();
      if (name !== 'https' && name !== 'mailto') return null;
    }
  }
  if (raw.startsWith('/')) return raw; // a single leading slash: `//` and `/\` were refused above
  const scheme = /^([A-Za-z][A-Za-z0-9+.-]*):/.exec(raw);
  if (scheme === null) return null; // a bare `foo/bar`, `?q`, `#x` or `.//x` is relative to the CURRENT page, which no caller can know: write the absolute in-app path
  const name = (scheme[1] ?? '').toLowerCase();
  if (name === 'mailto') return raw.length > 'mailto:'.length ? raw.slice(0, 7).toLowerCase() + raw.slice(7) : null;
  if (name !== 'https') return null;
  let url: URL;
  try {
    url = new URL(raw);
  } catch {
    return null;
  }
  if (url.protocol !== 'https:' || url.username !== '' || url.password !== '' || url.host === '') return null;
  const allowed = options.origins ?? [];
  return allowed.includes(url.origin) ? url.href : null;
}
