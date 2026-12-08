// The rules behind test/guard.test.ts, as plain functions over source TEXT so each one can be tried on a fixture.
// Trust model: a guard against MISTAKES by people and generators writing this app, not a defence against a deliberate
// adversary (an alias built from string pieces, say, gets past any text recogniser). Two kinds of rule:
//   ALLOW-LISTS  import-specifier, endpoint-import, import-meta, fetch-reference, ambient-global, remote-open (what a file may
//                touch is listed: the module specifiers, the api-client values, the environment variables read by name, the
//                free identifiers a file may use (APP_GLOBALS), the two files that may open a Remote).
//   DENY-LISTS   the named APIs (network-api, storage, format-api, float-coercion, dynamic-code, dangerous-html, inline-style)
//                and the literal shapes (raw-literal, url-literal, secret-env-name, raw-css, arithmetic, blank-target,
//                url-expression): a recogniser of text.
// EXCEPTIONS: ONE mechanism for every rule, the ALLOW list below (file, rule, the exact source line, a reason), with its count
// pinned in test/guard.test.ts. Every finding names what matched, why the rule exists and the two ways forward (ADVICE).
import { lex } from './lexer.ts';
import type { Token } from './lexer.ts';

export const RULES = [
  'import-specifier',
  'dynamic-import',
  'endpoint-import',
  'import-meta',
  'fetch-reference',
  'ambient-global',
  'remote-open',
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
  'arithmetic',
  'blank-target',
  'url-expression',
  'type-assertion',
  'any',
  'default-export',
  'ts-directive',
  'unterminated-string',
  'unterminated-jsx',
] as const;
export type Rule = (typeof RULES)[number];
/** Rules that are an allow-list (the rest are deny-lists). The README states the same split; the guard test pins it. */
export const ALLOW_LIST_RULES: readonly Rule[] = ['import-specifier', 'endpoint-import', 'import-meta', 'fetch-reference', 'ambient-global', 'remote-open'];

export interface Finding {
  readonly rule: Rule;
  readonly file: string;
  readonly line: number;
  /** The message: what matched, why the rule exists, the two ways forward. */
  readonly text: string;
  /** The trimmed source line the finding is on: what an ALLOW entry's `text` must equal. */
  readonly lineText: string;
}

/** Per rule: why it exists (one clause) and the way forward that changes the CODE. The other way is always an ALLOW entry. */
export const ADVICE: Readonly<Record<Rule, { readonly why: string; readonly instead: string }>> = {
  'import-specifier': { why: 'the app may touch only the modules on IMPORTABLE', instead: 'use one of them, or add the specifier to IMPORTABLE with its reason (the list is pinned)' },
  'dynamic-import': { why: 'every module must be known at build time', instead: 'write a static import' },
  'endpoint-import': { why: 'endpoint functions are named in wiring.ts only, so a screen cannot bypass the Source seam', instead: 'take a method of the Source instead' },
  'import-meta': { why: 'a whole `import.meta.env` would put every exposed variable in the bundle', instead: 'read `import.meta.env.<NAME>` in main.tsx for a NAME on ENV_NAMES' },
  'fetch-reference': { why: 'only the api-client talks to the network, through the one reference in wiring.ts', instead: 'go through a Source method' },
  'ambient-global': { why: 'a free global is how a page reaches the network, storage, the location or the console', instead: 'use a value you were given; for a name the app really needs add it to APP_GLOBALS with its reason (the list is pinned)' },
  'remote-open': { why: 'a Remote is opened in DataView.tsx and constructed in useRemote.ts, nowhere else', instead: 'render through DataView; import only the types from remote.ts' },
  'network-api': { why: 'only the api-client talks to the network', instead: 'go through a Source method' },
  storage: { why: 'the page keeps no data of its own (a stored value is a second source of truth)', instead: 'keep the state in React, or read it from the Source' },
  'format-api': { why: 'display text of a decimal is made by @ds-scope/format, one place', instead: 'call a @ds-scope/format function' },
  'float-coercion': { why: 'money must never become a float, and a rule on text cannot tell money from a page size', instead: 'keep the value a string; for a page size use a `<select>` over fixed values, or a string compared against a fixed list: no number is needed' },
  'dynamic-code': { why: 'code built from text is how injected text runs', instead: 'write the code' },
  'dangerous-html': { why: 'markup built from a string is how injected text runs', instead: 'render the text as a React child' },
  'inline-style': { why: 'style comes from tokens and components, not from a value in markup', instead: 'use a class from the stylesheet or a component of @ds-scope/ui' },
  'raw-literal': { why: 'a colour, size or duration is a design token, not a literal', instead: 'use `var(--ds-...)` in the stylesheet or a component prop' },
  'url-literal': { why: 'a URL is a deployment fact, so only the origins on URL_LITERALS may be written in code', instead: 'use a relative in-app path through `appPath`, or add the ORIGIN to URL_LITERALS (the list is pinned)' },
  'secret-env-name': { why: 'a secret-looking name in the page suggests a secret in the bundle', instead: 'rename it, and keep no secret in the browser' },
  'raw-css': { why: 'a colour, length or duration is a design token, not a literal', instead: 'use a `var(--ds-...)` token' },
  arithmetic: { why: 'arithmetic on a value that may be money coerces it to a float', instead: 'avoid it: `<ol>` numbers rows, a comparison needs none; text goes through @ds-scope/format' },
  'blank-target': { why: 'a page opened with target other than _self can reach window.opener', instead: 'add `rel="noopener"` in the same tag, or drop the target' },
  'url-expression': { why: 'a URL in an attribute must be reviewable as a literal or come from the one helper', instead: 'write a string literal, or `appPath(\'/x/{id}\', { id })` for an in-app link' },
  'type-assertion': { why: 'an assertion silences the compiler about a value the code has not checked', instead: 'narrow with a check, or parse the value' },
  any: { why: '`any` switches the compiler off for what flows through it', instead: 'write the type, or `unknown` and narrow' },
  'default-export': { why: 'a named export keeps one name for a thing across the code', instead: 'use a named export' },
  'ts-directive': { why: 'a directive comment hides a compiler error', instead: 'fix the type' },
  'unterminated-string': { why: 'a string that runs to the end of its line hides the rest of the line from every rule', instead: 'close the string' },
  'unterminated-jsx': { why: 'a JSX element or template the guard reads as never closing hides everything after it from every rule', instead: 'close the element, or rewrite the construct the guard mis-reads (wrap statement-like text in a string expression, `{\'…\'}`; write a generic function type with a `type` alias; make a closing tag match its opening tag)' },
};

/** What matched, why the rule exists (one clause), and the two ways forward: change the code, or one ALLOW entry plus the count. */
const message = (rule: Rule, what: string): string => `${what}. Why the rule exists: ${ADVICE[rule].why}. Two ways forward: change the code (${ADVICE[rule].instead}), or add an ALLOW entry { file, rule, text, why } in test/support/rules.ts and bump ALLOW_COUNT in test/guard.test.ts`;

/** One exception: this file, this rule, this exact (trimmed) source line, and why it is right. One entry covers ONE line. */
export interface AllowEntry {
  readonly file: string;
  readonly rule: Rule;
  readonly text: string;
  readonly why: string;
}
/**
 * The counted exceptions (paths relative to src/). An entry whose line no longer produces its finding is STALE; an entry without a
 * reason is refused; the number of entries is pinned as ALLOW_COUNT in test/guard.test.ts, so every addition shows in two places.
 */
export const ALLOW: readonly AllowEntry[] = [
  { file: 'useRemote.ts', rule: 'arithmetic', text: 'const reload = useCallback(() => setRound((r) => r + 1), []);', why: 'the reload counter: it counts calls and is never shown, never money' },
  { file: 'safeTarget.ts', rule: 'type-assertion', text: 'const brand = (value: string): SafeTarget => value as SafeTarget;', why: 'the ONE place that mints the SafeTarget brand: every other file is refused an assertion (test/nav-guard.test.ts counts this cast)' },
];
export const MIN_WHY_LENGTH = 20;
/** Whole reasons that say nothing. */
const PLACEHOLDER_WHY = new Set(['todo', 'fixme', 'tbd', 'n/a', 'na', 'temporary', 'xxx', 'none', 'because', 'ok']);
const wordsOf = (why: string): string[] => why.trim().split(/\s+/).filter((w) => /[A-Za-z]/.test(w));
/** Why a reason is refused, or null: at least MIN_WHY_LENGTH characters, at least three words, and not only placeholders. */
export function whyProblem(why: string): string | null {
  const t = why.trim();
  const words = wordsOf(t);
  if (t.length < MIN_WHY_LENGTH) return `shorter than ${MIN_WHY_LENGTH} characters`;
  if (words.length < 3) return 'fewer than three words';
  if (words.every((w) => PLACEHOLDER_WHY.has(w.toLowerCase().replace(/[^a-z/]/g, '')))) return 'only placeholder words';
  return null;
}

export interface AllowResult {
  readonly remaining: readonly Finding[];
  /** Entries that matched nothing. */
  readonly stale: readonly AllowEntry[];
  /** Entries whose reason is empty or too short to be one. */
  readonly unreasoned: readonly AllowEntry[];
}
/** Drops the findings an entry covers (file, rule and exact line text; one entry per line). */
export function applyAllow(findings: readonly Finding[], allow: readonly AllowEntry[]): AllowResult {
  const used = new Set<number>();
  const decided = new Map<string, boolean>();
  const remaining: Finding[] = [];
  for (const f of findings) {
    const key = `${f.file}\u0000${f.rule}\u0000${f.line}`;
    let covered = decided.get(key);
    if (covered === undefined) {
      const at = allow.findIndex((e, n) => !used.has(n) && e.file === f.file && e.rule === f.rule && e.text === f.lineText);
      covered = at >= 0;
      if (at >= 0) used.add(at);
      decided.set(key, covered);
    }
    if (!covered) remaining.push(f);
  }
  return { remaining, stale: allow.filter((_, n) => !used.has(n)), unreasoned: allow.filter((e) => whyProblem(e.why) !== null) };
}

/** The module specifiers the app may import, besides its own files (relative, with an extension: `.ts`, `.tsx`, `.css`). */
export const IMPORTABLE = ['react', 'react-dom', 'react-dom/client', '@ds-scope/ui', '@ds-scope/theme', '@ds-scope/theme/css', '@ds-scope/api-client', '@ds-scope/format'] as const;
/** The only VALUES a file other than wiring.ts may take from the api-client (types are free). Endpoint functions live in wiring.ts. */
export const CLIENT_VALUES = ['describeError', 'parseBase'] as const;
/** The globals the app really uses, each with the reason. A free identifier that is on neither this list nor the file's own list is a finding. */
export const APP_GLOBALS: Readonly<Record<string, string>> = {
  undefined: 'the absent value (`info.retry === undefined`)',
  AbortController: 'one per request in useRemote: its signal goes to the client',
  JSON: 'the request key is serialised in useRemote (a string, never shown)',
  Symbol: 'the private key of a Remote handle (remote.ts)',
  Error: 'main.tsx throws it when index.html has no root element',
  encodeURIComponent: 'appPath.ts encodes each parameter of an in-app path',
};
const APP_GLOBAL_NAMES: ReadonlySet<string> = new Set(Object.keys(APP_GLOBALS));
/** Globals a file may use ON TOP of APP_GLOBALS, per file. */
export const ALLOWED_AMBIENT: Readonly<Record<string, readonly string[]>> = { 'main.tsx': ['document'], 'wiring.ts': ['globalThis'], 'safeTarget.ts': ['decodeURIComponent'], 'navigation.ts': ['history', 'window'] };
/** The build variables the app reads, by name, in main.tsx (`import.meta.env.<NAME>`). `src/env.d.ts` declares exactly these (a test compares). */
export const ENV_NAMES = ['VITE_API_BASE_URL'] as const;
/** Helpers that may produce a URL for `src` / `href`, called with a string literal path as the whole expression. Add one here, with its reason, in the same change. */
export const URL_HELPERS: readonly string[] = ['appPath'];
/** Files that may import from `remote.ts` as a VALUE (the constructor in useRemote.ts, the key in openRemote.ts), and the one file that may import `openRemote.ts` at all. */
export const REMOTE_MAKERS = ['useRemote.ts', 'openRemote.ts'] as const;
export const REMOTE_OPENERS = ['DataView.tsx'] as const;
/** The ORIGINS (scheme://host[:port], no path) a URL literal may name: the local ones config.ts lists, plus any external site the app links to (add it here with a reason in the same change). */
export const URL_LITERALS = ['http://localhost', 'http://127.0.0.1'] as const;

// A Map, not an object: `constructor` and `toString` are names on every object, and a lookup of them must find nothing.
const BY_NAME = new Map<string, Rule>();
const register = (rule: Rule, names: string): void => names.split(' ').forEach((n) => BY_NAME.set(n, rule));
register('network-api', 'XMLHttpRequest WebSocket EventSource sendBeacon Worker SharedWorker BroadcastChannel importScripts');
register('storage', 'localStorage sessionStorage indexedDB caches cookie cookieStore');
register('format-api', 'Intl toLocaleString toLocaleDateString toLocaleTimeString toFixed toPrecision toExponential');
register('float-coercion', 'Number parseFloat parseInt Math');
register('dynamic-code', 'eval Function');
register('dangerous-html', 'innerHTML outerHTML insertAdjacentHTML srcdoc srcDoc dangerouslySetInnerHTML');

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


// ---- scope approximation for `ambient-global` (the lexer is not a parser) ----
// A name counts as DECLARED when, anywhere in the file, it is: in an import statement; after `function`, `class`, `interface`,
// `type`, `enum` or `namespace`; a member of an `enum` body; between `const` / `let` / `var` and the next `=`; inside a parameter
// list (a `(...)` followed by `=>`, or a function's own list, or a `catch`); or the single parameter of an arrow (`x =>`).
// A VALUE USE is a free name that is called, read with `.` `?.` `[`, tagged, constructed (`new`), returned, spread, or stands
// alone right after `=`, `(`, `,`, `{`, `[`, `?`, `&&`, `||`, `??`, `!`, `=>`, `;` or at the start of the file. Not value uses:
// names inside a `type` / `interface` statement, JSX text (the lexer makes it one token), attribute names, object keys, and a
// label before `:` at the start of a statement (`outer: for`).
// WHAT THIS IS NOT: scope analysis. It is a recogniser over tokens, and it errs in both directions:
//   - it OVER-declares: a name declared ANYWHERE in the file is declared everywhere, so a parameter called `name`, `open` or
//     `history` hides a real use of that global elsewhere in the same file (a documented limit: do not shadow a global);
//   - it can still REPORT a name in a position it does not recognise as a type or a declaration (a line the ALLOW list covers);
//   - a name is judged by position, so a use the position rules miss (a bare operand: `a + window`) is not seen.
const KEYWORDS = new Set('abstract as asserts async await break case catch class const continue debugger declare default delete do else enum export extends false finally for from function get if implements import in infer instanceof interface is keyof let namespace new null of private protected public readonly return satisfies set static super switch this throw true try type typeof var void while with yield string number boolean unknown never object symbol bigint'.split(' '));
const VALUE_KW_PREV = new Set(['new', 'return', 'typeof', 'await', 'void', 'delete', 'throw', 'yield', 'in', 'of', 'case', 'else']);
const VALUE_PREV = new Set(['=', '(', ',', '{', '[', '?', '??', '||', '&&', '!', '=>', ';', '...']);
const PARAM_KW = new Set(['if', 'while', 'for', 'switch', 'with']);

function declaredNames(toks: readonly Token[]): Set<string> {
  const d = new Set<string>();
  const closeOf = new Map<number, number>();
  const open: number[] = [];
  toks.forEach((t, i) => {
    if (t.kind !== 'punct') return;
    if (t.text === '(') open.push(i);
    else if (t.text === ')') { const o = open.pop(); if (o !== undefined) closeOf.set(o, i); }
  });
  for (let i = 0; i < toks.length; i++) {
    const t = toks[i];
    if (t === undefined) continue;
    const prev = toks[i - 1];
    const next = toks[i + 1];
    if (t.kind === 'id' && next !== undefined && next.kind === 'punct' && next.text === '=>') d.add(t.text);
    if (t.kind === 'id' && prev !== undefined && prev.kind === 'id' && ['function', 'class', 'interface', 'type', 'enum', 'namespace'].includes(prev.text)) d.add(t.text);
    if (t.kind === 'id' && t.text === 'enum' && !isP(prev, '.')) { // the members of an enum body are declarations
      let depth = 0;
      let started = false;
      for (let j = i + 1; j < toks.length; j++) {
        const u = toks[j];
        if (u === undefined) break;
        if (isP(u, '{')) { depth++; started = true; continue; }
        if (isP(u, '}')) { depth--; if (started && depth === 0) break; continue; }
        if (depth === 1 && u.kind === 'id' && (isP(toks[j - 1], '{') || isP(toks[j - 1], ','))) d.add(u.text);
      }
    }
    if (t.kind === 'id' && ['const', 'let', 'var'].includes(t.text) && !isP(prev, '.')) {
      let depth = 0;
      for (let j = i + 1; j < toks.length; j++) {
        const u = toks[j];
        if (u === undefined) break;
        if (u.kind === 'punct' && ['{', '[', '('].includes(u.text)) depth++;
        else if (u.kind === 'punct' && ['}', ']', ')'].includes(u.text)) depth--;
        else if (depth <= 0 && ((u.kind === 'punct' && (u.text === '=' || u.text === ';')) || (u.kind === 'id' && (u.text === 'of' || u.text === 'in')))) break;
        if (u.kind === 'id') d.add(u.text);
      }
    }
    if (t.kind === 'id' && t.text === 'import' && !isP(prev, '.')) {
      for (let j = i + 1; j < toks.length; j++) {
        const u = toks[j];
        if (u === undefined || u.kind === 'str' || isP(u, ';')) break;
        if (u.kind === 'id') d.add(u.text);
      }
    }
    if (isP(t, '(')) {
      const close = closeOf.get(i);
      if (close === undefined) continue;
      const after = toks[close + 1];
      const before = prev;
      const arrow = after !== undefined && after.kind === 'punct' && (after.text === '=>' || after.text === ':');
      const beforeIsCall = before !== undefined && before.kind === 'id' && !KEYWORDS.has(before.text) && before.text !== 'async' && !isId(toks[i - 2], 'function');
      let ownList = isId(before, 'function') || isId(toks[i - 2], 'function') || isId(before, 'catch');
      if (isP(before, '>')) { // function Name<T>(...)
        let g = i - 1; let angle = 0;
        for (; g >= 0 && i - g < 60; g--) { const u = toks[g]; if (isP(u, '>')) angle++; if (isP(u, '<')) { angle--; if (angle === 0) break; } }
        if (g > 0 && isId(toks[g - 2], 'function')) ownList = true;
      }
      const blocked = before !== undefined && before.kind === 'id' && PARAM_KW.has(before.text);
      if (!blocked && !beforeIsCall && (arrow || ownList)) for (let j = i + 1; j < close; j++) { const u = toks[j]; if (u !== undefined && u.kind === 'id') d.add(u.text); }
    }
  }
  return d;
}

/** Marks the token indexes inside a `type X = ...;` or `interface X { ... }` statement: types are not value uses. */
function typeStatementMask(toks: readonly Token[]): boolean[] {
  const mask: boolean[] = new Array<boolean>(toks.length).fill(false);
  for (let i = 0; i < toks.length; i++) {
    const t = toks[i];
    if (t === undefined || t.kind !== 'id' || isP(toks[i - 1], '.')) continue;
    const before = toks[i - 1];
    const starts = before === undefined || isP(before, ';') || isP(before, '}') || isP(before, '{') || isId(before, 'export') || isId(before, 'declare');
    if (!starts || toks[i + 1]?.kind !== 'id') continue;
    if (t.text === 'type' && (isP(toks[i + 2], '=') || isP(toks[i + 2], '<'))) {
      let depth = 0;
      for (let j = i; j < toks.length; j++) {
        const u = toks[j];
        if (u === undefined) break;
        if (u.kind === 'punct' && ['{', '(', '['].includes(u.text)) depth++;
        if (u.kind === 'punct' && ['}', ')', ']'].includes(u.text)) depth--;
        mask[j] = true;
        if (depth <= 0 && isP(u, ';')) break;
      }
    } else if (t.text === 'interface') {
      let depth = 0;
      let seen = false;
      for (let j = i; j < toks.length; j++) {
        const u = toks[j];
        if (u === undefined) break;
        mask[j] = true;
        if (isP(u, '{')) { depth++; seen = true; }
        if (isP(u, '}')) { depth--; if (seen && depth === 0) break; }
      }
    }
  }
  return mask;
}

/** Is the free name at token i a VALUE use (see above)? `declared` and `mask` come from the whole file. */
function isFreeValueUse(toks: readonly Token[], i: number, declared: ReadonlySet<string>, mask: readonly boolean[]): boolean {
  const t = toks[i];
  if (t === undefined || t.kind !== 'id' || KEYWORDS.has(t.text) || declared.has(t.text) || mask[i] === true) return false;
  const p = toks[i - 1];
  const n = toks[i + 1];
  if (isP(p, '.') || isP(p, '?.')) return false;
  if (p !== undefined && p.kind === 'id' && !VALUE_KW_PREV.has(p.text)) return false; // prose, a declaration, an attribute after a tag name
  const callish = n !== undefined && ((n.kind === 'punct' && ['(', '.', '?.', '['].includes(n.text)) || n.kind === 'tpl');
  if (!callish && n !== undefined && n.kind === 'punct' && n.text === '<') return false; // a generic type reference
  if (n !== undefined && n.kind === 'punct' && (n.text === ':' || n.text === '?') && p !== undefined && p.kind === 'punct' && (p.text === '{' || p.text === ',')) return false; // an object key or a member of a type
  if (n !== undefined && n.kind === 'punct' && n.text === ':' && (p === undefined || isP(p, ';') || isP(p, '}'))) return false; // a label (`outer: for`)
  if (p !== undefined && p.kind === 'id') return true; // new / return / typeof / ...
  if (p === undefined) return true;
  if (p.kind === 'tpl') return p.opens === true;
  if (p.kind !== 'punct') return false;
  if (p.text === ':') return callish;
  return VALUE_PREV.has(p.text);
}

const URL_ATTRS = new Set(['src', 'href', 'action', 'formAction', 'poster', 'srcSet', 'data']);
const OPERAND_END = new Set([')', ']']);

/** `import ... from 'spec'` / `export ... from 'spec'` whose string is toks[i]: is the statement type-only (`import type`, `export type`)? */
function statementIsTypeOnly(toks: readonly Token[], i: number): boolean {
  for (let j = i - 1; j >= 0 && i - j < 400; j--) {
    const u = toks[j];
    if (u === undefined) break;
    if (u.kind === 'id' && (u.text === 'import' || u.text === 'export')) return isId(toks[j + 1], 'type') && !isId(toks[j + 2], 'from') && !isP(toks[j + 2], ',');
    if (isP(u, ';')) break;
  }
  return false;
}

/** Does a test file import the entry file or the wiring, in any quote style, with or without the extension? Matched by the module's resolved name. */
export function importsEntryOrWiring(text: string): boolean {
  return /(?:\bfrom|\bimport)\s*\(?\s*(['"`])(?:[^'"`]*\/)?(?:wiring|main)(?:\.tsx?)?\1/.test(text);
}

export function checkSource(file: string, text: string): Finding[] {
  const out: Finding[] = [];
  const lines = text.split('\n');
  const add = (rule: Rule, line: number, what: string): void => {
    out.push({ rule, file, line, lineText: (lines[line - 1] ?? '').trim(), text: message(rule, what) });
  };
  const toks = lex(text, file.endsWith('.tsx'));
  const allowed = ALLOWED_AMBIENT[file] ?? [];
  const declared = declaredNames(toks);
  const typeMask = typeStatementMask(toks);
  const addArith = (line: number, what: string): void => add('arithmetic', line, `${what}: arithmetic on a non-literal value`);
  let fetchRefs = 0;
  for (let i = 0; i < toks.length; i++) {
    const t = toks[i];
    if (t === undefined) continue;
    const prev = toks[i - 1];
    const next = toks[i + 1];
    const member = isP(prev, '.') || isP(prev, '?.');
    if (t.kind === 'punct' && t.text === 'UNTERMINATED_JSX') add('unterminated-jsx', t.line, `the guard could not read this file to the end: a ${t.raw === 'template' ? 'template literal opened' : '`<`'} at line ${t.line} was read as ${t.raw === 'template' ? 'a template that never closes' : 'a JSX element that never closes'}; everything after it was not checked`);
    if (t.kind === 'punct' && t.text === 'JSX_STATEMENT') add('unterminated-jsx', t.line, `this line inside JSX text looks like a statement: either an element opened at line ${t.raw ?? '?'} never closed (a \`<\` at line ${t.raw ?? '?'} was read as an element; the guard resumed reading code here, and what was between them was not checked), or this is ordinary text: write it as a string expression \`{'…'}\``);
    if (t.kind === 'punct' && t.text === 'JSX_MISMATCH') {
      const [closeName, openName, openLine] = JSON.parse(t.raw ?? '[]') as [string, string, number];
      add('unterminated-jsx', t.line, `closing tag \`</${closeName}>\` at line ${t.line} does not match \`<${openName}>\` opened at line ${openLine}`);
    }
    if (t.kind === 'punct' && t.text === 'UNTERMINATED') add('unterminated-string', t.line, 'a string runs to the end of its line (an apostrophe in JSX text?)');
    if (t.kind === 'str' || t.kind === 'tpl') {
      const raw = t.raw ?? '';
      if (COLOUR.test(raw)) add('raw-literal', t.line, `a colour literal in a string: ${raw.slice(0, 40)}`);
      else if (SIZE.test(raw)) add('raw-literal', t.line, `a size or duration literal in a string: ${raw.slice(0, 40)}`);
      for (const u of raw.match(SCHEME_URL) ?? []) if (!(URL_LITERALS as readonly string[]).includes((/^[A-Za-z][A-Za-z0-9+.-]*:\/\/[^/?#\s]*/.exec(u)?.[0] ?? u).toLowerCase())) add('url-literal', t.line, `a URL literal: ${u.slice(0, 40)}`);
      for (const w of raw.match(/\b[A-Z][A-Z0-9_]{2,}\b/g) ?? []) if (SECRET_PART.test(w)) add('secret-env-name', t.line, `a secret-looking name in a string: ${w}`);
      const named = BY_NAME.get(raw);
      if (t.kind === 'str' && named !== undefined) add(named, t.line, `the name ${raw} written as a string`);
      if (t.kind === 'str' && raw === 'fetch') add('fetch-reference', t.line, 'fetch written as a string');
      if (t.kind === 'str' && (isId(prev, 'from') || isId(prev, 'import'))) {
        if (!isRelative(raw) && !(IMPORTABLE as readonly string[]).includes(raw)) add('import-specifier', t.line, `import of ${raw}`);
        const leaf = raw.split('/').pop()?.replace(/\.tsx?$/, '');
        if (leaf === 'openRemote' && !(REMOTE_OPENERS as readonly string[]).includes(file)) add('remote-open', t.line, `${file} imports openRemote: only src/DataView.tsx (this exact path) may, the value of a Remote is opened there and nowhere else`);
        if (leaf === 'remote' && isRelative(raw) && !statementIsTypeOnly(toks, i) && !(REMOTE_MAKERS as readonly string[]).includes(file)) add('remote-open', t.line, `${file} takes a value from remote.ts (the constructor, the key): only src/useRemote.ts and src/openRemote.ts (these exact paths) may; types are free`);
      }
      continue;
    }
    if (t.kind !== 'id') continue;
    if (SECRET_WORD.test(t.text) && SECRET_PART.test(t.text)) add('secret-env-name', t.line, `a secret-looking name: ${t.text}`);
    if (t.text === 'import' && !member) {
      if (isP(next, '(')) add('dynamic-import', t.line, 'import( is refused: every module is a static import');
      else if (isP(next, '.') && isId(toks[i + 2], 'meta')) {
        const name = toks[i + 6];
        const ok = file === 'main.tsx' && isP(toks[i + 3], '.') && isId(toks[i + 4], 'env') && isP(toks[i + 5], '.') && name !== undefined && name.kind === 'id' && (ENV_NAMES as readonly string[]).includes(name.text);
        if (!ok) add('import-meta', t.line, 'import.meta is read only in main.tsx, as `import.meta.env.<NAME>` for a NAME on ENV_NAMES: never the whole env object (the bundler would inline every exposed variable), never a computed member');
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
    if (rule !== undefined) add(rule, t.line, `${t.text} (a name the ${rule} rule refuses)`);
    else if (isFreeValueUse(toks, i, declared, typeMask) && !APP_GLOBAL_NAMES.has(t.text) && !allowed.includes(t.text)) add('ambient-global', t.line, `${t.text} is not on the app's list of globals (APP_GLOBALS)`);
    // a URL property or attribute takes a literal (or an allow-listed helper), never an expression
    if (URL_ATTRS.has(t.text) && !member && isP(next, '=') && isP(toks[i + 2], '{')) {
      let depth = 0;
      let j = i + 2;
      const body: Token[] = [];
      for (; j < toks.length; j++) {
        const u = toks[j];
        if (u === undefined) break;
        if (isP(u, '{')) depth++;
        if (isP(u, '}')) { depth--; if (depth === 0) break; }
        if (j > i + 2) body.push(u);
      }
      const literal = body.length === 1 && body[0] !== undefined && (body[0].kind === 'str' || (body[0].kind === 'tpl' && body[0].opens !== true));
      const first = body[0];
      let helper = false;
      if (first !== undefined && first.kind === 'id' && URL_HELPERS.includes(first.text) && isP(body[1], '(') && body[2]?.kind === 'str' && (body[2].raw ?? '').startsWith('/') && !(body[2].raw ?? '').startsWith('//') && !(body[2].raw ?? '').includes('://') && !(body[2].raw ?? '').includes('\\')) {
        let pd = 0;
        let close = -1;
        for (let k = 1; k < body.length; k++) { if (isP(body[k], '(')) pd++; if (isP(body[k], ')')) { pd--; if (pd === 0) { close = k; break; } } }
        helper = close === body.length - 1; // the call is the WHOLE expression, with a literal path
      }
      if (!literal && !helper) add('url-expression', t.line, `${t.text}={expression}: an expression in a URL attribute`);
    }
    if (URL_ATTRS.has(t.text) && member && isP(next, '=')) add('url-expression', t.line, `assigning ${t.text} from code`);
    if (t.text === 'target' && !member && isP(next, '=')) {
      const v = toks[i + 2];
      const safe = v !== undefined && v.kind === 'str' && ['_self', '_parent', '_top'].includes(v.raw ?? '');
      if (!safe) {
        let a = i; while (a > 0 && i - a < 200 && !isP(toks[a], '<')) a--;
        let z = i; while (z < toks.length && z - i < 200 && !isP(toks[z], '>')) z++;
        let hasRel = false;
        for (let k = a; k < z; k++) if (isId(toks[k], 'rel') && isP(toks[k + 1], '=') && toks[k + 2]?.kind === 'str' && /\bnoopener\b/.test(toks[k + 2]?.raw ?? '')) hasRel = true;
        if (!hasRel) add('blank-target', t.line, 'target other than _self without rel="noopener": the opened page can reach window.opener');
      }
    }
  }
  // arithmetic: the app does no arithmetic on what it shows; a float coercion hides in `+x`, `x * 1`, `x - 0`
  for (let i = 0; i < toks.length; i++) {
    const t = toks[i];
    if (t === undefined || t.kind !== 'punct') continue;
    const prev = toks[i - 1];
    const next = toks[i + 1];
    const tx = t.text;
    if (['*', '**', '%', '++', '--', '+=', '-=', '*=', '/=', '%='].includes(tx)) {
      if (tx === '*' && (isId(prev, 'import') || isId(prev, 'export') || isId(prev, 'function'))) continue;
      addArith(t.line, tx);
    } else if (tx === '/') {
      if (isP(prev, '<') || isP(next, '>')) continue; // a JSX closing or self-closing tag
      addArith(t.line, tx);
    } else if (tx === '+' || tx === '-') {
      const operandBefore = prev !== undefined && (prev.kind === 'id' || prev.kind === 'num' || prev.kind === 'str' || prev.kind === 'tpl' || (prev.kind === 'punct' && OPERAND_END.has(prev.text))) && !(prev.kind === 'id' && VALUE_KW_PREV.has(prev.text)) && !(prev.kind === 'tpl' && prev.opens === true);
      if (!operandBefore) { if (next !== undefined && next.kind === 'num') continue; addArith(t.line, `unary ${tx}`); continue; }
      if (tx === '+' && ((prev !== undefined && (prev.kind === 'str' || prev.kind === 'tpl')) || (next !== undefined && (next.kind === 'str' || next.kind === 'tpl')))) continue; // string concatenation
      addArith(t.line, `binary ${tx}`);
    }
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
  const orig = css.split('\n');
  lines.forEach((ln, n) => {
    for (const m of ln.matchAll(/#[0-9a-fA-F]{3,8}\b|\b(?:rgb|rgba|hsl|hsla|hwb|lab|lch|oklab|oklch|color-mix)\(/g)) out.push({ rule: 'raw-css', file, line: n + 1, lineText: (orig[n] ?? '').trim(), text: message('raw-css', `a raw colour ${m[0]}`) });
    for (const m of ln.matchAll(/(?<![\w.#-])(\d*\.?\d+)(px|rem|em|ex|ch|vh|vw|vmin|vmax|pt|pc|cm|mm|in|ms|s)\b/g)) if (Number.parseFloat(m[1] ?? '0') !== 0) out.push({ rule: 'raw-css', file, line: n + 1, lineText: (orig[n] ?? '').trim(), text: message('raw-css', `a raw length or duration ${m[0]}`) });
  });
  return out;
}
