// The rules behind test/guard.test.ts, as plain functions over source TEXT so each one can be tried on a fixture.
// Trust model: a guard against MISTAKES by people and generators writing this app, not a defence against a deliberate
// adversary (an alias built from string pieces, say, gets past any text recogniser). Two kinds of rule:
//   ALLOW-LISTS  import-specifier, endpoint-import, import-meta, fetch-reference, ambient-global (the names a file may touch
//                are listed per file; the ambient universe is a closed list of browser and Node globals).
//   DENY-LISTS   the named APIs (network-api, storage, format-api, float-coercion, dynamic-code, dangerous-html, inline-style)
//                and the literal shapes (raw-literal, url-literal, secret-env-name, raw-css): a recogniser of text.
import { lex } from './lexer.ts';
import type { Token } from './lexer.ts';

export const RULES = [
  'import-specifier',
  'dynamic-import',
  'endpoint-import',
  'import-meta',
  'fetch-reference',
  'ambient-global',
  'network-api',
  'storage',
  'format-api',
  'float-coercion',
  'dynamic-code',
  'dangerous-html',
  'inline-style',
  'raw-literal',
  'url-literal',
  'secret-env-name',
  'raw-css',
  'type-assertion',
  'any',
  'default-export',
  'ts-directive',
  'unterminated-string',
] as const;
export type Rule = (typeof RULES)[number];
/** Rules that are an allow-list (the rest are deny-lists). The README states the same split; the guard test pins it. */
export const ALLOW_LIST_RULES: readonly Rule[] = ['import-specifier', 'endpoint-import', 'import-meta', 'fetch-reference', 'ambient-global'];

export interface Finding {
  readonly rule: Rule;
  readonly file: string;
  readonly line: number;
  readonly text: string;
}

/** The module specifiers the app may import, besides its own files (relative, with an extension: `.ts`, `.tsx`, `.css`). */
export const IMPORTABLE = ['react', 'react-dom', 'react-dom/client', '@ds-scope/ui', '@ds-scope/theme', '@ds-scope/theme/css', '@ds-scope/api-client', '@ds-scope/format'] as const;
/** The only VALUES a file other than wiring.ts may take from the api-client (types are free). Endpoint functions live in wiring.ts. */
export const CLIENT_VALUES = ['describeError', 'parseBase'] as const;
/** Ambient names a file may touch, per file. Everything else in AMBIENT is refused. */
export const ALLOWED_AMBIENT: Readonly<Record<string, readonly string[]>> = { 'main.tsx': ['document'], 'wiring.ts': ['globalThis'] };
/** The origins a string may name: the local ones the config accepts over plain http. No other URL literal exists in src. */
export const URL_LITERALS = ['http://localhost', 'http://127.0.0.1'] as const;

const AMBIENT = ['window', 'document', 'globalThis', 'self', 'navigator', 'location', 'history', 'screen', 'process', 'require', 'module', 'exports', 'Buffer', 'global'];
// A Map, not an object: `constructor` and `toString` are names on every object, and a lookup of them must find nothing.
const BY_NAME = new Map<string, Rule>();
const register = (rule: Rule, names: string): void => names.split(' ').forEach((n) => BY_NAME.set(n, rule));
register('network-api', 'XMLHttpRequest WebSocket EventSource sendBeacon Worker SharedWorker BroadcastChannel importScripts');
register('storage', 'localStorage sessionStorage indexedDB caches cookie cookieStore');
register('format-api', 'Intl toLocaleString toLocaleDateString toLocaleTimeString toFixed toPrecision toExponential');
register('float-coercion', 'Number parseFloat parseInt Math');
register('dynamic-code', 'eval Function');
register('dangerous-html', 'innerHTML outerHTML insertAdjacentHTML srcdoc dangerouslySetInnerHTML');

const SIZE = /(?<![\w.#-])\d*\.?\d+(px|rem|em|ex|ch|vh|vw|vmin|vmax|pt|pc|cm|mm|ms|s|%)(?![\w])/;
const COLOUR = /#[0-9a-fA-F]{3,8}\b|\b(?:rgb|rgba|hsl|hsla|hwb|lab|lch|oklab|oklch|color-mix)\(/;
const SCHEME_URL = /[A-Za-z][A-Za-z0-9+.-]*:\/\/[^\s'"`]*/g;
const SECRET_WORD = /^[A-Z][A-Z0-9_]*$/;
const SECRET_PART = /(KEY|SECRET|TOKEN|PASSWORD|PASSWD)/;

const isRelative = (spec: string): boolean => /^\.\.?\/.+\.(ts|tsx|css)$/.test(spec);
const isP = (t: Token | undefined, text: string): boolean => t !== undefined && t.kind === 'punct' && t.text === text;
const isId = (t: Token | undefined, text: string): boolean => t !== undefined && t.kind === 'id' && t.text === text;

/** `import [type] { a, type b, c as d } from 'spec'` at token i: the names taken as values, or null for a default / namespace form. */
function importedValues(toks: readonly Token[], i: number): { readonly spec: string; readonly values: readonly string[] } | null {
  let j = i + 1;
  let typeOnly = false;
  if (isId(toks[j], 'type') && !isId(toks[j + 1], 'from') && !isP(toks[j + 1], ',')) { typeOnly = true; j++; }
  const values: string[] = [];
  let inBraces = false;
  for (let n = 0; j < toks.length && n < 400; j++, n++) {
    const t = toks[j];
    if (t === undefined) break;
    if (isP(t, '{')) { inBraces = true; continue; }
    if (isP(t, '}')) { inBraces = false; continue; }
    if (isId(t, 'from')) {
      const s = toks[j + 1];
      if (s === undefined || s.kind !== 'str') return null;
      return { spec: s.raw ?? '', values: typeOnly ? [] : values };
    }
    if (t.kind === 'punct' && t.text === ';') return null;
    if (t.kind !== 'id') continue;
    if (inBraces) {
      const prev = toks[j - 1];
      if (!(isP(prev, '{') || isP(prev, ','))) continue;
      if (t.text === 'type' && toks[j + 1]?.kind === 'id' && !isId(toks[j + 1], 'as')) { j++; continue; }
      values.push(t.text);
    } else if (!(t.text === 'type')) values.push('*');
  }
  return null;
}

export function checkSource(file: string, text: string): Finding[] {
  const out: Finding[] = [];
  const add = (rule: Rule, line: number, what: string): void => void out.push({ rule, file, line, text: what });
  const toks = lex(text);
  const allowed = ALLOWED_AMBIENT[file] ?? [];
  let fetchRefs = 0;
  for (let i = 0; i < toks.length; i++) {
    const t = toks[i];
    if (t === undefined) continue;
    const prev = toks[i - 1];
    const next = toks[i + 1];
    const member = isP(prev, '.') || isP(prev, '?.');
    if (t.kind === 'punct' && t.text === 'UNTERMINATED') add('unterminated-string', t.line, 'a string runs to the end of its line (an apostrophe in JSX text?)');
    if (t.kind === 'str' || t.kind === 'tpl') {
      const raw = t.raw ?? '';
      if (COLOUR.test(raw)) add('raw-literal', t.line, `a colour literal in a string: ${raw.slice(0, 40)}`);
      else if (SIZE.test(raw)) add('raw-literal', t.line, `a size or duration literal in a string: ${raw.slice(0, 40)}`);
      for (const u of raw.match(SCHEME_URL) ?? []) if (!(URL_LITERALS as readonly string[]).includes(u)) add('url-literal', t.line, `a URL literal: ${u.slice(0, 40)}`);
      for (const w of raw.match(/\b[A-Z][A-Z0-9_]{2,}\b/g) ?? []) if (SECRET_PART.test(w)) add('secret-env-name', t.line, `a secret-looking name in a string: ${w}`);
      const named = BY_NAME.get(raw);
      if (t.kind === 'str' && named !== undefined) add(named, t.line, `the name ${raw} written as a string`);
      if (t.kind === 'str' && raw === 'fetch') add('fetch-reference', t.line, 'fetch written as a string');
      if (t.kind === 'str' && (isId(prev, 'from') || isId(prev, 'import'))) {
        if (!isRelative(raw) && !(IMPORTABLE as readonly string[]).includes(raw)) add('import-specifier', t.line, `import of ${raw}`);
      }
      continue;
    }
    if (t.kind !== 'id') continue;
    if (SECRET_WORD.test(t.text) && SECRET_PART.test(t.text)) add('secret-env-name', t.line, `a secret-looking name: ${t.text}`);
    if (t.text === 'import' && !member) {
      if (isP(next, '(')) add('dynamic-import', t.line, 'import( is refused: every module is a static import');
      else if (isP(next, '.') && isId(toks[i + 2], 'meta')) {
        const ok = file === 'main.tsx' && isP(toks[i + 3], '.') && isId(toks[i + 4], 'env') && isP(toks[i + 5], ')');
        if (!ok) add('import-meta', t.line, 'import.meta is read only in main.tsx, as the whole `import.meta.env` argument');
      } else {
        const imp = importedValues(toks, i);
        if (imp !== null && imp.spec === '@ds-scope/api-client' && file !== 'wiring.ts') {
          for (const v of imp.values) if (!(CLIENT_VALUES as readonly string[]).includes(v)) add('endpoint-import', t.line, `the value ${v} of the api-client is taken outside wiring.ts`);
        }
      }
    }
    if (t.text === 'fetch') {
      if (file === 'wiring.ts' && isP(next, ':') && (isP(prev, ',') || isP(prev, '{'))) continue; // the ClientConfig key, not a reference
      const shape = file === 'wiring.ts' && isP(prev, '.') && isId(toks[i - 2], 'globalThis') && isP(next, '.') && isId(toks[i + 2], 'bind');
      if (shape) fetchRefs++;
      if (!shape || fetchRefs > 1) add('fetch-reference', t.line, 'fetch: only one `globalThis.fetch.bind(...)` reference, in wiring.ts, never a call');
      continue;
    }
    if (t.text === 'export' && isId(next, 'default')) add('default-export', t.line, 'export default');
    if (t.text === 'any') add('any', t.line, 'any');
    if (t.text === 'as' && !isId(next, 'const')) add('type-assertion', t.line, 'a type assertion (as)');
    if (t.text === 'style' && (member || isP(next, '=') || isP(next, ':'))) add('inline-style', t.line, 'a style attribute or property');
    const rule = BY_NAME.get(t.text);
    if (rule !== undefined) add(rule, t.line, t.text);
    if (!member && !(t.text === 'module' && isId(prev, 'declare')) && AMBIENT.includes(t.text) && !allowed.includes(t.text)) add('ambient-global', t.line, `the ambient name ${t.text} is not on this file's allow-list`);
  }
  if (/@ts-(?:ignore|nocheck|expect-error)/.test(text)) add('ts-directive', 1, 'a @ts- directive comment');
  return out;
}

const stripComments = (css: string): string => css.replace(/\/\*[\s\S]*?\*\//g, (m) => m.replace(/[^\n]/g, ' '));

/** Raw values in a stylesheet: after the comments, the custom-property names and the class names are removed, no colour, length or duration remains but a zero. */
export function checkCss(file: string, css: string): Finding[] {
  const out: Finding[] = [];
  const body = stripComments(css).replace(/--[\w-]+/g, '').replace(/\.[A-Za-z_-][\w-]*/g, '');
  const lines = body.split('\n');
  lines.forEach((ln, n) => {
    for (const m of ln.matchAll(/#[0-9a-fA-F]{3,8}\b|\b(?:rgb|rgba|hsl|hsla|hwb|lab|lch|oklab|oklch|color-mix)\(/g)) out.push({ rule: 'raw-css', file, line: n + 1, text: `a raw colour ${m[0]}` });
    for (const m of ln.matchAll(/(?<![\w.#-])(\d*\.?\d+)(px|rem|em|ex|ch|vh|vw|vmin|vmax|pt|pc|cm|mm|in|ms|s)\b/g)) if (Number.parseFloat(m[1] ?? '0') !== 0) out.push({ rule: 'raw-css', file, line: n + 1, text: `a raw length or duration ${m[0]}` });
  });
  return out;
}
