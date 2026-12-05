// The rules behind test/guard.test.ts, as plain functions over source TEXT so each can be tried on a fixture.
// The TypeScript lexer is a small state machine in the style of the one in the web-react `format` package's
// test/guard.test.ts (comments dropped by state, strings and template text kept apart from code, `${...}` code scanned);
// it is a recogniser of this package's own sources, not a TypeScript parser. Known limit: JSX text is not code, and an
// apostrophe inside it looks like the start of a string; the lexer reports such a line as `unterminated-string`
// instead of silently hiding the rest of it (write `&apos;` or move the text into a string).
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { CSS_PROPS, keyframeNames, lineIndex, parseCss, declValueFindings, preludeFindings, stripCss, valueFindings } from './css.ts';

export interface Finding {
  readonly rule: Rule;
  readonly file: string;
  readonly line: number;
  readonly text: string;
}

export interface Token {
  readonly kind: 'id' | 'num' | 'str' | 'tpl' | 'regex' | 'punct';
  readonly text: string;
  /** The content of a string or template chunk (unblanked); equal to `text` for the other kinds. */
  readonly raw: string;
  readonly line: number;
  /** A template chunk that ends in `${`: code follows. */
  readonly opens?: boolean;
}

export const RULES = [
  'raw-colour',
  'raw-length',
  'raw-duration',
  'raw-number',
  'raw-value',
  'important',
  'unknown-token',
  'dangerous-html',
  'module-scope-global',
  'default-export',
  'react-fc',
  'any',
  'type-assertion',
  'non-null',
  'ts-directive',
  'inline-style',
  'intl-rebind',
  'server-directive',
  'unterminated-string',
  'component-files',
  'export-without-test',
  'component-not-exported',
  'css-not-imported',
  'accessible-name-call',
] as const;
export type Rule = (typeof RULES)[number];

const MULTI = ['!==', '===', '...', '=>', '==', '!=', '<=', '>=', '&&', '||', '??', '?.', '++', '--'];
const ID_START = /[A-Za-z_$]/;
const ID_PART = /[A-Za-z0-9_$]/;
const REGEX_AFTER_KEYWORD = new Set(['return', 'typeof', 'case', 'in', 'of', 'delete', 'void', 'throw', 'new', 'instanceof', 'else', 'do', 'await', 'yield']);
const VALUE_KEYWORDS = new Set([...REGEX_AFTER_KEYWORD, 'as', 'satisfies', 'extends', 'if', 'while', 'for', 'with', 'import', 'export', 'from', 'default']);

export function lex(src: string): { tokens: Token[]; unterminated: number[] } {
  const tokens: Token[] = [];
  const unterminated: number[] = [];
  let i = 0;
  let line = 1;
  const stack: ('code' | 'tpl')[] = ['code'];
  const braces: number[] = [0];
  const push = (kind: Token['kind'], text: string, raw: string, opens?: boolean): void => {
    tokens.push({ kind, text, raw, line, ...(opens === true ? { opens } : {}) });
  };
  const regexAllowed = (): boolean => {
    const p = tokens[tokens.length - 1];
    if (p === undefined) return true;
    if (p.kind === 'punct') return ![')', ']', '}', '<'].includes(p.text);
    if (p.kind === 'id') return REGEX_AFTER_KEYWORD.has(p.text);
    if (p.kind === 'tpl') return p.opens === true;
    return false;
  };
  const template = (): void => {
    let raw = '';
    while (i < src.length) {
      const c = src[i] ?? '';
      if (c === '\\') {
        raw += src.slice(i, i + 2);
        i += 2;
        continue;
      }
      if (c === '`') {
        i++;
        push('tpl', ' ', raw);
        stack.pop();
        braces.pop();
        return;
      }
      if (c === '$' && src[i + 1] === '{') {
        i += 2;
        push('tpl', ' ', raw, true);
        stack.push('code');
        braces.push(0);
        return;
      }
      if (c === '\n') line++;
      raw += c;
      i++;
    }
  };
  while (i < src.length) {
    if (stack[stack.length - 1] === 'tpl') {
      template();
      continue;
    }
    const c = src[i] ?? '';
    const two = src.slice(i, i + 2);
    if (c === '\n') {
      line++;
      i++;
      continue;
    }
    if (c === ' ' || c === '\t' || c === '\r') {
      i++;
      continue;
    }
    if (two === '//') {
      while (i < src.length && src[i] !== '\n') i++;
      continue;
    }
    if (two === '/*') {
      i += 2;
      while (i < src.length && src.slice(i, i + 2) !== '*/') {
        if (src[i] === '\n') line++;
        i++;
      }
      i += 2;
      continue;
    }
    if (c === '"' || c === "'") {
      let j = i + 1;
      while (j < src.length && src[j] !== c && src[j] !== '\n') j += src[j] === '\\' ? 2 : 1;
      if (src[j] !== c) unterminated.push(line);
      push('str', ' ', src.slice(i + 1, j));
      i = src[j] === c ? j + 1 : j;
      continue;
    }
    if (c === '`') {
      i++;
      stack.push('tpl');
      braces.push(0);
      continue;
    }
    if (c === '/' && regexAllowed()) {
      let j = i + 1;
      let inClass = false;
      while (j < src.length && (src[j] !== '/' || inClass) && src[j] !== '\n') {
        if (src[j] === '\\') j++;
        else if (src[j] === '[') inClass = true;
        else if (src[j] === ']') inClass = false;
        j++;
      }
      j++;
      while (j < src.length && ID_PART.test(src[j] ?? '')) j++;
      push('regex', '/re/', '/re/');
      i = j;
      continue;
    }
    if (ID_START.test(c)) {
      let j = i + 1;
      while (j < src.length && ID_PART.test(src[j] ?? '')) j++;
      push('id', src.slice(i, j), src.slice(i, j));
      i = j;
      continue;
    }
    if (/[0-9]/.test(c)) {
      let j = i + 1;
      while (j < src.length && /[\w.]/.test(src[j] ?? '')) j++;
      push('num', src.slice(i, j), src.slice(i, j));
      i = j;
      continue;
    }
    const multi = MULTI.find((m) => src.startsWith(m, i));
    const text = multi ?? c;
    i += text.length;
    if (text === '{') braces[braces.length - 1] = (braces[braces.length - 1] ?? 0) + 1;
    if (text === '}') {
      if ((braces[braces.length - 1] ?? 0) === 0 && stack.length > 1) {
        // the `}` that closes a template substitution: template text continues
        stack.pop();
        braces.pop();
        continue;
      }
      braces[braces.length - 1] = (braces[braces.length - 1] ?? 0) - 1;
    }
    push('punct', text, text);
  }
  return { tokens, unterminated };
}

// ---- raw values: colours, lengths, durations (decision 3). Exemptions, as data:
//   colour   `transparent`, `currentcolor`, `inherit` and `none` are keywords, not colours.
//   length   `0` with any unit, and the 1px hairline. Percentages, unitless numbers (line-height, flex, opacity,
//            z-index ...), `deg`/`turn` angles and `fr` are not lengths.
//   duration `0s` and `0ms`.
const COLOUR_FUNCTIONS = /\b(?:rgb|rgba|hsl|hsla|hwb|lab|lch|oklab|oklch|color|color-mix|light-dark)\(/g;
const HEX_COLOUR = /#[0-9a-fA-F]{3,8}\b/g;
const LENGTH = /(?<![\w.#])(?<!\w-)(\d*\.?\d+)(px|rem|em|ex|ch|vh|vw|vmin|vmax|vb|vi|svh|svw|dvh|dvw|lvh|lvw|pt|pc|cm|mm|in|cap|lh|rlh)\b/g;
const DURATION = /(?<![\w.#])(?<!\w-)(\d*\.?\d+)(ms|s)\b/g;

function isZero(n: string): boolean {
  return /^0*\.?0*$/.test(n) && /0/.test(n);
}

export function rawValueFindings(text: string, file: string, lineOf: (index: number) => number): Finding[] {
  const out: Finding[] = [];
  const add = (rule: Rule, index: number, t: string): void => {
    out.push({ rule, file, line: lineOf(index), text: t });
  };
  for (const m of text.matchAll(HEX_COLOUR)) add('raw-colour', m.index, m[0]);
  for (const m of text.matchAll(COLOUR_FUNCTIONS)) add('raw-colour', m.index, m[0]);
  for (const m of text.matchAll(LENGTH)) {
    const n = m[1] ?? '';
    if (isZero(n)) continue;
    if (m[0] === '1px') continue;
    add('raw-length', m.index, m[0]);
  }
  for (const m of text.matchAll(DURATION)) {
    if (isZero(m[1] ?? '')) continue;
    add('raw-duration', m.index, m[0]);
  }
  return out;
}

/**
 * CSS findings: every declaration's value under the allow-list grammar of test/css.ts (a token, an explicit keyword, an
 * explicit function, a number only where the per-property table allows), plus at-rule headers and `!important`.
 * `known` is the set of custom property names a component may read (the theme contract's variables).
 */
export function cssFindings(src: string, file: string, known: ReadonlySet<string>): Finding[] {
  const parsed = parseCss(stripCss(src));
  const keyframes = keyframeNames(parsed);
  const out: Finding[] = [];
  for (const p of parsed.preludes) for (const f of preludeFindings(p.text)) out.push({ rule: f.rule, file, line: p.line, text: f.text });
  for (const d of parsed.decls) {
    if (d.important) out.push({ rule: 'important', file, line: d.line, text: `${d.prop}: ${d.value} !important` });
    if (d.prop.startsWith('--') && !d.prop.startsWith('--_')) out.push({ rule: 'unknown-token', file, line: d.line, text: `${d.prop} declared (a component-private property starts with --_)` });
    // A system colour is exempt only inside `@media (forced-colors: active)` (css.ts reads the at-rules of the declaration).
    for (const f of declValueFindings(d, { known, keyframes })) out.push({ rule: f.rule, file, line: d.line, text: f.text });
  }
  // A private `--_x` is not a place to hide a value: its value must obey the grammar of EVERY property where `var(--_x)` is used in
  // this file (directly, or through another private variable), so `--_z: 9999; z-index: var(--_z)` is the raw-number it is.
  const uses = new Map<string, Set<string>>();
  const use = (name: string, prop: string): boolean => {
    const set = uses.get(name) ?? new Set<string>();
    uses.set(name, set);
    const before = set.size;
    set.add(prop);
    return set.size !== before;
  };
  for (const d of parsed.decls) for (const m of d.value.matchAll(/var\(\s*(--_[\w-]+)/g)) use(m[1] ?? '', d.prop);
  for (let changed = true; changed; ) {
    changed = false;
    for (const d of parsed.decls) {
      if (!d.prop.startsWith('--_')) continue;
      for (const m of d.value.matchAll(/var\(\s*(--_[\w-]+)/g)) for (const p of uses.get(d.prop) ?? []) changed = (p.startsWith('--_') ? false : use(m[1] ?? '', p)) || changed;
    }
  }
  // `--_x: Highlight` is already a finding where it is declared: a custom property is not a colour property, so the exemption (colour
  // properties only) never applies to it. This loop then judges the same value under each property that USES it, with no at-rules (valueFindings,
  // not declValueFindings), so the use as a colour is reported too, strict, naming the property. Handing it the exemption would drop that finding.
  const seen = new Set(out.map((f) => `${f.rule}|${f.line}|${f.text}`));
  for (const d of parsed.decls) {
    if (!d.prop.startsWith('--_')) continue;
    for (const p of uses.get(d.prop) ?? []) {
      if (p.startsWith('--_')) continue;
      for (const f of valueFindings(p, d.value, { known, keyframes })) {
        if (seen.has(`${f.rule}|${d.line}|${f.text}`)) continue;
        seen.add(`${f.rule}|${d.line}|${f.text}`);
        out.push({ rule: f.rule, file, line: d.line, text: `${f.text} (${d.prop} is used by ${p})` });
      }
    }
  }
  return out;
}

// ---- values that reach a style or a presentational attribute from TypeScript: the same grammar as the stylesheets.
const PRESENTATIONAL = new Set(['fill', 'stroke', 'stopcolor', 'floodcolor', 'lightingcolor', 'color', 'bgcolor']);
const PRESENTATIONAL_PROP: Record<string, string> = { fill: 'fill', stroke: 'stroke', stopcolor: 'stop-color', floodcolor: 'flood-color', lightingcolor: 'lighting-color', color: 'color', bgcolor: 'background-color' };

/** The JSX attribute name that ends at token `k` (`stop-color` is three tokens), or null when `k` is not in an attribute position. */
function attributeName(t: readonly Token[], k: number): string | null {
  let j = k;
  let name = t[j]?.text ?? '';
  while (t[j - 1]?.text === '-' && t[j - 2]?.kind === 'id') {
    name = `${t[j - 2]?.text ?? ''}-${name}`;
    j -= 2;
  }
  const before = t[j - 1];
  if (before === undefined || (before.kind === 'id' && ['const', 'let', 'var', 'return', 'typeof', 'in', 'of'].includes(before.text))) return null;
  if (!(before.kind === 'id' || before.kind === 'str' || before.kind === 'tpl' || before.text === '}' || before.text === '"')) return null;
  const key = name.replace(/-/g, '').toLowerCase();
  return PRESENTATIONAL.has(key) ? key : null;
}

/**
 * The string literals an attribute expression can evaluate to, when it is made ONLY of literals in a conditional
 * (`on ? 'red' : 'none'`; `undefined` and `null` mean "no attribute"); null for anything else (an identifier, a call, a
 * template with a substitution): that is not checkable.
 */
function literalBranches(e: readonly Token[]): Token[] | null {
  const only = e.length === 1 ? e[0] : undefined;
  if (only !== undefined) {
    if (only.kind === 'str' || (only.kind === 'tpl' && only.opens !== true)) return [only];
    return only.kind === 'id' && (only.text === 'undefined' || only.text === 'null') ? [] : null;
  }
  let depth = 0;
  let q = -1;
  for (let j = 0; j < e.length && q < 0; j++) {
    const x = e[j];
    if (x?.kind !== 'punct') continue;
    if (['(', '[', '{'].includes(x.text)) depth++;
    else if ([')', ']', '}'].includes(x.text)) depth--;
    else if (x.text === '?' && depth === 0) q = j;
  }
  if (q < 0) return null;
  let c = -1;
  let nested = 0;
  depth = 0;
  for (let j = q + 1; j < e.length && c < 0; j++) {
    const x = e[j];
    if (x?.kind !== 'punct') continue;
    if (['(', '[', '{'].includes(x.text)) depth++;
    else if ([')', ']', '}'].includes(x.text)) depth--;
    else if (depth === 0 && x.text === '?') nested++;
    else if (depth === 0 && x.text === ':') {
      if (nested === 0) c = j;
      else nested--;
    }
  }
  if (c < 0) return null;
  const a = literalBranches(e.slice(q + 1, c));
  const b = literalBranches(e.slice(c + 1));
  return a !== null && b !== null ? [...a, ...b] : null;
}

/** A colour attribute holds a token, `currentColor`, `none`, `inherit`, `transparent` or a `url(#id)` reference; nothing else. */
function presentationalFindings(key: string, value: string, known: ReadonlySet<string>): { rule: Rule; text: string }[] {
  if (/^\s*url\(#[\w-]+\)\s*$/.test(value)) return [];
  return valueFindings(PRESENTATIONAL_PROP[key] ?? key, value.trim(), { known });
}

/** CSS written inside a string or template chunk (`color: red; margin: 12px`): each recognised declaration obeys the grammar. */
function declarationTextFindings(text: string, known: ReadonlySet<string>): { rule: Rule; text: string }[] {
  const out: { rule: Rule; text: string }[] = [];
  for (const m of text.matchAll(/(?:^|[;{])\s*([a-zA-Z-]+)\s*:\s*([^;{}]*)/g)) {
    const prop = (m[1] ?? '').toLowerCase();
    const value = (m[2] ?? '').trim();
    if (!CSS_PROPS.has(prop) || value === '') continue;
    out.push(...valueFindings(prop, value, { known }));
  }
  return out;
}

const GLOBALS = new Set(['document', 'window', 'navigator', 'localStorage', 'sessionStorage', 'location', 'matchMedia', 'history']);
const FC_NAMES = new Set(['FC', 'FunctionComponent', 'VFC', 'VoidFunctionComponent']);
const HTML_SINKS = new Set(['dangerouslySetInnerHTML', 'innerHTML', 'outerHTML', 'insertAdjacentHTML']);

/** TypeScript / TSX findings for one source file. */
export function tsFindings(src: string, file: string, known: ReadonlySet<string> = new Set()): Finding[] {
  const { tokens: t, unterminated } = lex(src);
  const lineOf = lineIndex(src);
  const out: Finding[] = [];
  const add = (rule: Rule, line: number, text: string): void => {
    out.push({ rule, file, line, text });
  };
  for (const line of unterminated) add('unterminated-string', line, 'a string that does not end on its line');
  for (const m of src.matchAll(/@ts-(?:ignore|expect-error|nocheck)/g)) add('ts-directive', lineOf(m.index), m[0]);

  // Brace kinds: a `{` that follows an operator or an opener holds data (eager); any other holds code (a body).
  const kinds: ('data' | 'code')[] = [];
  let lazy = false;
  let alias: 'none' | 'import' | 'export-braces' | 'export-star' = 'none';
  let aliasDepth = 0;
  // `style:` is the ECMA-402 option (decimal | percent | currency | unit), not CSS, ONLY as a key of an object literal that is the
  // first plain argument of `Intl.<Name>(` / `new Intl.<Name>(`. Fail closed: (1) per file, every `Intl` token must be a bare namespace
  // read (followed by `.`, not preceded by `.`), else a shadowed or re-bound `Intl` could be a look-alike and nothing is exempt; (2) per
  // call, only plain argument tokens (identifier, string, number, `.`, `,`, a balanced `(...)`) may sit between the `(` and the `{`.
  const intlTrusted = t.every((x, i) => x.kind !== 'id' || x.text !== 'Intl' || (t[i + 1]?.text === '.' && t[i - 1]?.text !== '.'));
  const plainArg = (x: Token): boolean => x.kind === 'id' || x.kind === 'str' || x.kind === 'num' || x.text === '.' || x.text === ',';
  const intlOptionBraces = new Set<number>();
  if (intlTrusted) {
    for (let k = 0; k < t.length; k++) {
      if (t[k]?.text !== '(' || t[k - 1]?.kind !== 'id' || t[k - 2]?.text !== '.' || t[k - 3]?.text !== 'Intl') continue;
      let nest = 0;
      for (let m = k + 1; m < t.length; m++) {
        const x = t[m];
        if (x === undefined) break;
        if (x.text === '(' && x.kind === 'punct') nest++;
        else if (x.text === ')' && x.kind === 'punct') {
          if (nest === 0) break;
          nest--;
        } else if (x.text === '{' && x.kind === 'punct') {
          if (nest === 0 && (t[m - 1]?.text === '(' || t[m - 1]?.text === ',')) intlOptionBraces.add(m);
          break;
        } else if (!plainArg(x)) break;
      }
    }
  }
  const brackets: boolean[] = [];
  for (let k = 0; k < t.length; k++) {
    const tok = t[k];
    if (tok === undefined) continue;
    const prev = t[k - 1];
    const next = t[k + 1];
    if (tok.kind === 'str' || tok.kind === 'tpl') {
      const text = tok.raw;
      for (const f of rawValueFindings(text, file, () => tok.line)) out.push(f);
      for (const f of declarationTextFindings(text, known)) out.push({ rule: f.rule, file, line: tok.line, text: f.text });
      if (tok.kind === 'str' && /^use (?:client|server)$/.test(text)) add('server-directive', tok.line, `'${text}'`);
      if (text.includes('react-server-dom')) add('server-directive', tok.line, text);
      if (HTML_SINKS.has(text)) add('dangerous-html', tok.line, text);
      if ((tok.kind === 'str' || tok.opens !== true) && text === 'Intl') add('intl-rebind', tok.line, "'Intl'");
      if (alias === 'import' || alias === 'export-star') alias = 'none';
    }
    if (tok.kind === 'punct' && tok.text === '=' && prev?.kind === 'id') {
      const name = attributeName(t, k - 1);
      if (name !== null && next?.text === '{') {
        let depth = 0;
        let end = k + 1;
        for (; end < t.length; end++) {
          if (t[end]?.text === '{' && t[end]?.kind === 'punct') depth++;
          if (t[end]?.text === '}' && t[end]?.kind === 'punct' && --depth === 0) break;
        }
        const literals = literalBranches(t.slice(k + 2, end));
        if (literals === null) add('raw-value', tok.line, `${name}={...}: not checkable (an identifier or other expression): write a string literal, or a conditional of string literals, or use a class and CSS`);
        else for (const value of literals) for (const f of presentationalFindings(name, value.raw, known)) out.push({ rule: f.rule, file, line: value.line, text: `${name}=${value.raw}: ${f.text}` });
      } else if (name !== null && next !== undefined && (next.kind === 'str' || (next.kind === 'tpl' && next.opens !== true))) {
        for (const f of presentationalFindings(name, next.raw, known)) out.push({ rule: f.rule, file, line: next.line, text: `${name}=${next.raw}: ${f.text}` });
      }
    }
    if (tok.kind === 'id') {
      if (HTML_SINKS.has(tok.text)) add('dangerous-html', tok.line, tok.text);
      if (tok.text === 'any' && prev?.text !== '.') add('any', tok.line, 'any');
      if (FC_NAMES.has(tok.text)) add('react-fc', tok.line, tok.text);
      if (tok.text === 'default' && prev?.text === 'export') add('default-export', tok.line, 'export default');
      if (tok.text === 'default' && prev?.text === 'as') add('default-export', tok.line, 'export { x as default }');
      const intlOption = next?.text === ':' && (prev?.text === '{' || prev?.text === ',') && brackets[brackets.length - 1] === true;
      if (tok.text === 'style' && prev?.text !== '.' && !intlOption && (next?.text === '=' || next?.text === ':' || next?.text === '?')) add('inline-style', tok.line, 'style');
      // `Intl` is only ever read as `Intl.<Name>`: a rebind (`globalThis.Intl = x`, `{ Intl: x }`, `namespace Intl`, `'Intl'` as a key) would let a look-alike pass the inline-style exemption from another file.
      if (tok.text === 'Intl' && (next?.text !== '.' || prev?.text === '.' || prev?.text === 'namespace' || prev?.text === 'module')) add('intl-rebind', tok.line, 'Intl');
      if (tok.text === 'import') alias = 'import';
      if (tok.text === 'export') {
        const after = next?.text === 'type' ? t[k + 2] : next;
        if (after?.text === '{') {
          alias = 'export-braces';
          aliasDepth = 0;
        } else if (after?.text === '*') alias = 'export-star';
      }
      if (tok.text === 'as' && alias === 'none' && next?.text !== 'const') add('type-assertion', tok.line, 'as');
      if (GLOBALS.has(tok.text) && kinds.every((x) => x === 'data') && !lazy && prev?.text !== '.' && prev?.text !== 'typeof' && prev?.text !== '?.') add('module-scope-global', tok.line, tok.text);
      if (tok.text === 'function' || tok.text === 'class') lazy = true;
    }
    if (tok.kind === 'punct') {
      if (tok.text === '(' || tok.text === '[' || tok.text === '{') {
        brackets.push(intlOptionBraces.has(k));
      } else if (tok.text === ')' || tok.text === ']' || tok.text === '}') brackets.pop();
      if (tok.text === '=>') lazy = true;
      if (tok.text === ';') lazy = false;
      if (tok.text === '{') {
        kinds.push(prev !== undefined && ['=', '(', ',', ':', '[', '?', '??', '||', '&&', '...'].includes(prev.text) || prev?.text === 'return' ? 'data' : 'code');
        if (alias === 'export-braces') aliasDepth++;
      }
      if (tok.text === '}') {
        kinds.pop();
        if (alias === 'export-braces') {
          aliasDepth--;
          if (aliasDepth <= 0) alias = 'none';
        }
        if (kinds.length === 0) lazy = false;
      }
      if (tok.text === '!' && prev !== undefined) {
        const valueEnd = prev.kind === 'id' ? !VALUE_KEYWORDS.has(prev.text) : prev.kind === 'str' || prev.kind === 'num' || prev.text === ')' || prev.text === ']';
        if (valueEnd) add('non-null', tok.line, '!');
      }
    }
  }
  return out;
}

// ---- component directories (the rule the next components live under)
/** Exports of `src/index.ts` that come from a component file: `{ name, from }` pairs (type-only exports are skipped). */
export function indexExports(indexSource: string): { name: string; from: string }[] {
  const { tokens: t } = lex(indexSource);
  const out: { name: string; from: string }[] = [];
  let start = 0;
  for (let k = 0; k < t.length; k++) {
    const tok = t[k];
    if (tok?.kind !== 'str') continue;
    let head = t.slice(start, k);
    while (head[0]?.text === ';') head = head.slice(1);
    start = k + 1;
    if (head[0]?.text !== 'export' || head[1]?.text === 'type') continue;
    let inBraces = false;
    for (const h of head) {
      if (h.text === '{') inBraces = true;
      else if (h.text === '}') inBraces = false;
      else if (inBraces && h.kind === 'id' && h.text !== 'type' && h.text !== 'as') out.push({ name: h.text, from: tok.raw });
    }
  }
  return out;
}

const COMPONENT_NAME = /^[A-Z][A-Za-z0-9]*$/;

/**
 * Structure findings for `<srcDir>/components/*` and `<srcDir>/index.ts`. `interactive` names the components that render something a
 * keyboard user can focus (decided from the rendered rows, `rendersInteractive` in test/support/rendered.ts: this module reads text and
 * renders nothing); the test of each must call `expectAccessibleName(`.
 */
export function structureFindings(srcDir: string, interactive: ReadonlySet<string> = new Set()): Finding[] {
  const out: Finding[] = [];
  const add = (rule: Rule, file: string, text: string): void => {
    out.push({ rule, file, line: 1, text });
  };
  const root = join(srcDir, 'components');
  const dirs = existsSync(root) ? readdirSync(root, { withFileTypes: true }).filter((d) => d.isDirectory()).map((d) => d.name).sort() : [];
  const indexFile = join(srcDir, 'index.ts');
  const exported = existsSync(indexFile) ? indexExports(readFileSync(indexFile, 'utf8')) : [];
  for (const name of dirs) {
    const dir = join(root, name);
    const has = (f: string): boolean => existsSync(join(dir, f));
    if (!COMPONENT_NAME.test(name)) add('component-files', dir, `${name}: a component directory is named in PascalCase`);
    for (const f of [`${name}.tsx`, `${name}.test.tsx`]) if (!has(f)) add('component-files', dir, `${name}/${f} is missing`);
    if (!has(`${name}.css`) && !has(`${name}.module.css`)) add('component-files', dir, `${name}/${name}.css (or ${name}.module.css) is missing`);
    if (!exported.some((e) => e.name === name && e.from === `./components/${name}/${name}.tsx`)) {
      add('component-not-exported', indexFile, `${name} has no \`export { ${name} } from './components/${name}/${name}.tsx'\` in src/index.ts`);
    }
    if (has(`${name}.tsx`)) {
      const source = readFileSync(join(dir, `${name}.tsx`), 'utf8');
      const imports = lex(source).tokens.filter((x) => x.kind === 'str').map((x) => x.raw);
      if (!imports.includes(`./${name}.css`) && !imports.includes(`./${name}.module.css`)) add('css-not-imported', join(dir, `${name}.tsx`), `${name}.tsx does not import its stylesheet`);
      if (interactive.has(name) && has(`${name}.test.tsx`)) {
        const test = lex(readFileSync(join(dir, `${name}.test.tsx`), 'utf8')).tokens;
        const called = test.some((x, k) => x.kind === 'id' && x.text === 'expectAccessibleName' && test[k + 1]?.text === '(');
        if (!called) add('accessible-name-call', join(dir, `${name}.test.tsx`), `${name} is interactive and its test never calls expectAccessibleName(`);
      }
    }
  }
  for (const e of exported) {
    const m = /^\.\/components\/([^/]+)\/\1\.tsx$/.exec(e.from);
    const comp = m?.[1];
    if (comp === undefined) continue;
    if (!existsSync(join(root, comp, `${comp}.test.tsx`))) add('export-without-test', indexFile, `${e.name} is exported from src/index.ts but ${comp}/${comp}.test.tsx does not exist`);
  }
  return out;
}

/** All `*.ts`/`*.tsx`/`*.css` files under `dir`, relative paths, sorted, excluding test files for the TS rules. */
export function walk(dir: string, rel = ''): string[] {
  const out: string[] = [];
  for (const d of readdirSync(join(dir, rel), { withFileTypes: true })) {
    const r = rel === '' ? d.name : `${rel}/${d.name}`;
    if (d.isDirectory()) out.push(...walk(dir, r));
    else out.push(r);
  }
  return out.sort();
}

/** TypeScript findings for every `.ts`, `.tsx`, `.mts` and `.cts` source under `dir` (declaration files included: they are sources too). */
export function tsFindingsIn(dir: string, known: ReadonlySet<string> = new Set()): Finding[] {
  const out: Finding[] = [];
  for (const f of walk(dir).filter((x) => /\.(?:ts|tsx|mts|cts)$/.test(x))) out.push(...tsFindings(readFileSync(join(dir, f), 'utf8'), f, known));
  return out;
}
