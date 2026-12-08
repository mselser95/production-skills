import { appPath } from './appPath.ts';

/**
 * The ONE place a string that did not come from this source file becomes a navigation target (`location`, `window.open`, a router push, a bound
 * `href`, `src`, `action` or `formaction`). The sinks themselves live in ONE file, `src/navigation.ts`, whose wrappers take the branded `SafeTarget` this
 * file returns (`appTarget` and `linkTarget` return it too); every other file is refused any mention of a sink name, of `SafeTarget`, of a type assertion
 * (except `as const`), of an overload or of a `declare` (ESLint and the guard rule `navigation-sink`), and a bound href/src/action must be exactly one
 * `linkTarget(...)` / `appTarget(...)` call. So an untrusted string reaches a sink only through this validator.
 *
 * Returns the target to use, or `null` (the caller shows nothing and does not navigate). Accepted, and nothing else:
 *  - an in-app path: one leading `/`, then anything but a second `/` or a backslash (`//evil` and `/\evil` are protocol-relative to a browser);
 *  - `mailto:` followed by an address part with no space;
 *  - an absolute `https:` URL whose origin is in `options.origins` (the caller's allow-list of exact origins, `https://api.example.test`); no credentials.
 * Refused whatever the case or spelling: `javascript:`, `data:`, `vbscript:`, `blob:`, `file:`, any other scheme, protocol-relative forms, a backslash
 * anywhere, a control character or a space anywhere (leading or inside: browsers strip tab, CR and LF inside a scheme, so `java\tscript:` is `javascript:`),
 * and any form that DECODES (percent-decoding, repeated up to three times) to one of those.
 */
declare const BRAND: unique symbol;
/**
 * A string that `safeTarget` (or `appTarget`) produced. The brand exists only in the type: a plain string, a concatenation, `safeTarget(x) ?? y`
 * and a template literal are NOT assignable to it, so every navigation wrapper in `src/navigation.ts` (the only file that touches a sink) takes
 * this type and an unchecked string does not compile (test/safeTarget.types.test.ts holds the compile-error proofs).
 */
export type SafeTarget = string & { readonly [BRAND]: true };
const brand = (value: string): SafeTarget => value as SafeTarget;

export interface SafeTargetOptions {
  /** Exact origins (`https://host[:port]`, no path) an absolute `https:` target may have. Empty or absent: no absolute `https:` target is accepted. */
  readonly origins?: readonly string[];
}

// C0 controls, space, DEL and the C1 range, plus the Unicode line separators: none belongs in a target, and the browser would drop or reinterpret some.
const FORBIDDEN = /[\x00-\x20\x7f-\x9f\xa0\u{2028}\u{2029}\u{feff}]/u;
// A DECODED form may hold a space (a legitimate `/a%20b`), but no control character: `%0a`, `%09` and `%00` are refused.
const FORBIDDEN_DECODED = /[\x00-\x1f\x7f-\x9f\u{2028}\u{2029}\u{feff}]/u;
const MAX_DECODES = 3;
const BASE = 'http://localhost'; // only a parse base for in-app paths: the origin is compared, nothing is ever requested
const MAILTO_PARAMS: readonly string[] = ['subject', 'body'];

/** Every form the input takes after 0 to MAX_DECODES rounds of percent-decoding; `null` when a round cannot decode (a lone `%` is kept as text, a malformed escape ends the decoding). */
function decodings(input: string): string[] {
  const out = [input];
  let current = input;
  while (out.length <= MAX_DECODES) {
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

// ONE address: a plain local part, one `@`, a dotted host; no `%` at all (an encoded `,`, `;`, `?` or line break cannot ride in it), no `,` `;` `<` `>` `"` `&` `#`.
const MAILTO_ADDRESS = /^[A-Za-z0-9._+-]{1,64}@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+$/;
const CONTROL = /[\x00-\x1f\x7f-\x9f\u{2028}\u{2029}\u{feff}]/u;

/** `mailto:` + one address + optional `subject` and `body`, REBUILT from the parsed parts (never the raw text): values are decoded once, refused if they hold a control character (a header break), and re-encoded. */
function mailto(rest: string): SafeTarget | null {
  const q = rest.indexOf('?');
  const address = q === -1 ? rest : rest.slice(0, q);
  if (address.length > 254 || !MAILTO_ADDRESS.test(address)) return null;
  if (q === -1) return brand('mailto:' + address);
  const seen = new Set<string>();
  const pairs: string[] = [];
  for (const pair of rest.slice(q).slice(1).split('&')) {
    const eq = pair.indexOf('=');
    const key = (eq === -1 ? pair : pair.slice(0, eq)).toLowerCase();
    if (eq === -1 || !MAILTO_PARAMS.includes(key) || seen.has(key)) return null;
    seen.add(key);
    let value: string;
    try {
      value = decodeURIComponent(pair.slice(eq).slice(1));
    } catch {
      return null;
    }
    if (CONTROL.test(value) || value.length > 1000) return null;
    pairs.push(key + '=' + encodeURIComponent(value));
  }
  return brand('mailto:' + address + '?' + pairs.join('&'));
}

export function safeTarget(raw: unknown, options: SafeTargetOptions = {}): SafeTarget | null {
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
  if (raw.startsWith('/')) {
    // The CANONICAL form is what is returned (parsed against a fixed base: dot segments resolved, nothing else changed), and the canonical form is
    // checked again: `/..//evil` and `/.//evil` resolve to `//evil`, which a browser reads as another host.
    let parsed: URL;
    try {
      parsed = new URL(raw, BASE);
    } catch {
      return null;
    }
    const canonical = `${parsed.pathname}${parsed.search}${parsed.hash}`;
    if (parsed.origin !== BASE || !canonical.startsWith('/') || canonical.startsWith('//') || canonical.includes('\\')) return null;
    return brand(canonical);
  }
  const scheme = /^([A-Za-z][A-Za-z0-9+.-]*):/.exec(raw);
  if (scheme === null) return null; // a bare `foo/bar`, `?q`, `#x` or `.//x` is relative to the CURRENT page, which no caller can know: write the absolute in-app path
  const name = (scheme[1] ?? '').toLowerCase();
  if (name === 'mailto') return mailto(raw.slice('mailto:'.length));
  if (name !== 'https') return null;
  let url: URL;
  try {
    url = new URL(raw);
  } catch {
    return null;
  }
  if (url.protocol !== 'https:' || url.username !== '' || url.password !== '' || url.host === '') return null;
  const allowed = options.origins ?? [];
  return allowed.includes(url.origin) ? brand(url.href) : null;
}

/** An in-app path from a LITERAL template and string parameters, as a SafeTarget (`appPath` builds it, `safeTarget` checks the result again). */
export function appTarget(template: string, params: Readonly<Record<string, string>> = {}): SafeTarget {
  return safeTarget(appPath(template, params)) ?? brand('/');
}

/** For a template binding (`:href="linkTarget(x)"`): the checked target, or `/` when the value is refused. The only form a bound href, src or action may take. */
export function linkTarget(raw: unknown, options: SafeTargetOptions = {}): SafeTarget {
  return safeTarget(raw, options) ?? brand('/');
}
