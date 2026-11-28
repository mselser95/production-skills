// provenance: candidate; ttl: 2027-06-30; subject: the package source reads a response body in one place, carries no type assertion, float coercion, any, console or foreign import, and its manifest and tsconfig stay pinned
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, posix } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { z } from 'zod';
import { lex } from './lexer.ts';
import type { Token } from './lexer.ts';
import { OPTIONAL_REFUSED as OPTIONAL_MESSAGE } from './schema-walk.ts';

// Trust model: this guards against the MISTAKES of an ordinary maintainer (a `.json()` added in a component-shaped
// helper, an `as Account` to silence the compiler, a `Number(amount)` for a quick sum). It is not a defence against
// a deliberate evasion (a computed property name, an alias of `fetch`, a bitwise `| 0`): those are the reviewer's
// and the app's eslint configuration's job. The scanner runs on tokens from test/lexer.ts, so comments, strings and
// regex literals hide nothing and fake nothing. There is NO escape marker and NO allow-list: a rule that needs an
// exception is changed here, visibly, together with the README.

export interface Finding { readonly rule: string; readonly file: string; readonly line: number; readonly text: string }

const SOURCE_EXT = ['.ts', '.mts', '.cts', '.tsx'];
const REFUSED_EXT = ['.js', '.mjs', '.cjs', '.jsx'];
const CLOSERS = new Set([')', ']', '}']);
const KEYWORDS = new Set(['return', 'typeof', 'case', 'in', 'of', 'delete', 'void', 'throw', 'new', 'instanceof', 'else', 'do', 'await', 'yield', 'export', 'import', 'extends', 'as']);
// NUMBERS, an ALLOW-list. `Number` may appear in src/ ONLY as `Number.<member>` with a member listed here, the two
// that src uses today for validation WITHOUT conversion (request.ts and url.ts: isSafeInteger; parse.ts: isInteger).
// Anything else under `Number.` (parseFloat, parseInt, isFinite, EPSILON, a computed ['x']) is a finding, and `Number`
// as a call, a `new`, a callback (`.map(Number)`), an alias (`const n = Number`) or an object key is a finding. To add
// a member: add it here with a reason and a control in 'numbers: ...' below. Differs from packages/format's guard,
// which DENIES `Number(` and `Number.parse*`: that spelling list lets `.map(Number)` and `Number.isFinite` pass.
export const NUMBER_MEMBERS: ReadonlySet<string> = new Set(['isSafeInteger', 'isInteger']);
// `parseFloat` / `parseInt` are refused as an identifier wherever it appears (bare, after a dot, as a value, as a key).
const NUMBER_PARSERS = new Set(['parseFloat', 'parseInt']);
// Global coercers: refused as a call AND as a value (`.map(String)`). A member of another object with the name is not.
const GLOBAL_COERCERS = new Set(['String', 'BigInt', 'isFinite', 'isNaN']);
const GLOBAL_OBJECTS = new Set(['globalThis', 'window', 'self', 'global']);
const FLOAT_MEMBERS = new Set(['toFixed', 'toPrecision', 'toExponential', 'toLocaleString', 'toString', 'valueOf']);
const ARITH = new Set(['*', '/', '%', '**', '*=', '/=', '%=', '**=']);
const BITWISE = new Set(['~', '^', '|=', '&=', '^=', '<<=', '>>=', '>>>=']);
// RESPONSE BODY, an allow-list of ONE place: outside parse.ts no member access (`.x` or `?.x`) is named like this, on
// anything. What in src/ would hit it: `spec.body` in request.ts (the REQUEST payload being sent: allowed there, and
// only with the receiver named `spec`); the `body` OBJECT KEY of fetch's init (`{ body }`, `body?: string`) is not a
// member access and passes. `init.body = ...` is a finding: build the init object literally. A destructuring
// DECLARATION (`const { body } = res`, `const { json: j } = res`) whose key is on the list is a finding too
// (`destructuredBodyKeys`); a destructured PARAMETER (`({ body }) => ...`) is indistinguishable from an object
// literal and is not seen (a deliberate evasion).
const BODY_MEMBERS = new Set(['body', 'json', 'text', 'arrayBuffer', 'blob', 'formData', 'bytes', 'getReader']);
const AMBIENT = new Set(['TextDecoder', 'ReadableStream', 'Blob', 'console', 'localStorage', 'sessionStorage', 'indexedDB', 'document', 'window', 'globalThis', 'self', 'process', 'XMLHttpRequest', 'WebSocket', 'EventSource', 'sendBeacon', 'eval', 'Function', 'require', 'cookieStore', 'Date', 'Intl']);
// `Date` and `Intl` are refused as ambient names: src/ uses neither (a timestamp stays an ISO STRING in the schemas and
// is converted for display by the format package), so a `Date.parse(s)` / `new Date(s)` / `Intl.*` on a response value
// is a finding here instead of a README caveat. A need for one is a change to this list, made visibly, with a reason.
const ZOD_BANNED = new Set(['transform', 'preprocess', 'looseObject', 'passthrough', 'strip', 'catchall']);
// ZOD and SCHEMAS. Schemas are built ONLY in src/schemas/; everywhere else a schema is passed along by its imported name.
// A rule on member NAMES outside src/schemas/ cannot tell a schema from a string or a promise (it blocked `promise.catch`,
// `result.value`, a field called `description`, and still let `.toLowerCase()` through), so outside src/schemas/ the rules
// are about SYNTAX, and need no list of method names:
//  Layer 1. After `z.` in src/ only the members ZOD_MEMBERS, and down a call chain that starts at one only ZOD_METHODS.
//  Layer 2. In files under src/schemas/ EVERY member name (`x.name`, `x?.name`, on ANY receiver, a named schema included)
//     must be a ZOD_METHODS entry or a SCHEMA_NON_ZOD_MEMBERS entry, and a computed member (`x[...]`) is a finding. So
//     `AccountSchema.partial()`, `DecimalString.catch('0')`, `.loose()`, `.default()`, `.extend()`, `.or()`, `.optional()`
//     are findings in a schema file whatever they are called on.
//  R1 (rule `zod-value`). Outside src/schemas/ zod is a TYPE: the only import is `import type { z } from 'zod'` (a value
//     import is a finding, and a value use of a type-only import does not compile), and after `z.` only ZOD_TYPE_MEMBERS.
//  R2 (rules `schema-use`, `schema-import`). Outside src/schemas/ every NON-type binding imported from a path under
//     `schemas` is a schema binding (the package exports only `...Schema` names and `pageOf` from src/schemas/index.ts: a
//     test below pins that). A binding may appear ONLY in: its import, as the whole value of the `schema:` property of a
//     `request(` spec literal (or the first argument of `parseResponse(`), as the whole argument of `pageOf(` where that
//     call is itself such a value, in a `typeof X`
//     type query, and in the export list of src/index.ts. Followed by `.`, `[`, `(`, `?.`, assigned, passed on, spread,
//     put in an array or under another key, returned: a finding. A namespace import, a default import, `export *` and a
//     dynamic import of a schemas path are findings.
//  R3 (rule `schema-form`). Outside src/schemas/ a schema is handed to the package in two places only, and R3 looks at
//     those two and at no other `schema` token (a parameter, a string, an OpenAPI `{ schema: {...} }` are ordinary code):
//     (a) the spec argument of `request(` is an object literal WRITTEN AT THE CALL (not a variable, a spread, a call, a
//     conditional, a member), with no spread and no computed key inside it, whose `schema` property is a schema binding
//     or `pageOf(` a schema binding `)`, or which says `expect: 'no-content'` (and then has no schema); (b) the first
//     argument of `parseResponse(` is a schema binding or `pageOf(` a schema binding `)`. Anything else is a finding.
//     The two FORWARDER files (request.ts, parse.ts: SCHEMA_FORWARDERS) carry the parameter on: they may spell exactly
//     `schema: S` (the type of the parameter), `parseResponse(spec.schema, ...` in request.ts and `schema.safeParse(` in
//     parse.ts, and nothing else with the name `schema`.
//  Inside src/schemas/ two more rules close the helper road (a refinement written elsewhere and imported):
//     `schema-import-outside`: a schema file imports ONLY from `zod` and from other files under src/schemas/;
//     `schema-write`: no assignment to a member (`a.b = x`, `a.b.c += x`, `a.b++`) and no `delete`; the mutating methods
//     (`push`, `splice`, `sort`, `Object.assign`, ...) are member names, which layer 2 already refuses.
// Findings say how to extend. test/schema-walk.test.ts is the RUNTIME backstop over everything under src/schemas/.
export const ZOD_MEMBERS: ReadonlySet<string> = new Set([
  'strictObject', // objects that refuse an unknown key
  'string', // strings; decimals and timestamps stay strings
  'int', // safe integers
  'array', // lists
  'boolean', // flags: strict, no coercion ("true", 1 and null are refused)
  'literal', // one constant value (a string, number or boolean literal): the walk checks the value is a primitive
  'enum', // a closed set of string literals: the walk checks every value is a string
  'iso', // namespace: only z.iso.datetime (ZOD_ISO)
  'ZodType', // the schema type in signatures
  'ZodError', // the error type parse.ts reads paths and codes from
  'output', // z.output<typeof Schema>
]);
export const ZOD_ISO: ReadonlySet<string> = new Set(['datetime']);
export const ZOD_METHODS: ReadonlySet<string> = new Set([
  'regex', 'min', 'max', 'positive', 'nonnegative', 'nullable', // shape and range of one field
  'superRefine', // cross-field checks that report a path and a code, never a value
]);
/** The members of NON-zod values that the files under src/schemas/ use today (read off the shipped files). */
export const SCHEMA_NON_ZOD_MEMBERS: ReadonlyMap<string, string> = new Map([
  ['addIssue', 'ctx.addIssue(...) in a superRefine: how a cross-field check reports a path and a code'],
  ['items', 'envelope.items: the parsed list a cross-field check counts'],
  ['page', 'envelope.page: the parsed page object a cross-field check reads'],
  ['limit', 'envelope.page.limit: the number a cross-field check compares with'],
  ['total', 'envelope.page.total: the number a cross-field check compares with'],
  ['length', 'items.length: the count a cross-field check compares'],
]);
/** Outside src/schemas/ zod is a type: the members that may follow `z.` there (`z.output<S>`, `z.ZodType`, `z.ZodError`). */
export const ZOD_TYPE_MEMBERS: ReadonlySet<string> = new Set(['output', 'ZodType', 'ZodError']);
/** The two files that carry a schema parameter on (R3): request.ts and parse.ts. */
export const SCHEMA_FORWARDERS: readonly string[] = ['request.ts', 'parse.ts'];
/** The one file that may re-export a schema binding (the package's public surface). */
export const SCHEMA_REEXPORT_FILE = 'index.ts';
export const BARE_ALLOW: readonly string[] = ['zod'];
/** Files that may mention `unknown`: the one place that holds a not-yet-validated JSON value. */
export const UNKNOWN_FILES: readonly string[] = ['parse.ts'];

const isIdent = (t: Token | undefined, text: string): boolean => t !== undefined && t.kind === 'id' && t.text === text;
const isP = (t: Token | undefined, text: string): boolean => t !== undefined && t.kind === 'punct' && t.text === text;
function endsValue(p: Token | undefined): boolean {
  if (p === undefined) return false;
  if (p.kind === 'id') return !KEYWORDS.has(p.text);
  if (p.kind === 'punct') return CLOSERS.has(p.text);
  if (p.kind === 'tpl') return p.opens !== true;
  return true;
}

/** The index of the `)` that closes the `(` at `open`, or t.length when unbalanced. */
function closeOf(t: readonly Token[], open: number): number {
  let depth = 0;
  for (let j = open; j < t.length; j++) {
    if (isP(t[j], '(')) depth++;
    else if (isP(t[j], ')') && --depth === 0) return j;
  }
  return t.length;
}

/**
 * The index of the `(` of a CALL whose name is the token at `k`: `name(`, or `name<type arguments>(` with the angle brackets
 * balanced (`request<Foo<Bar<Baz>>>(`; the lexer reads `>>>` as one token, so each `>` counts). -1 when it is not a call:
 * `request < x`, a name followed by anything else, an unbalanced `<`.
 */
export function callOpen(t: readonly Token[], k: number): number {
  if (isP(t[k + 1], '(')) return k + 1;
  if (!isP(t[k + 1], '<')) return -1;
  let depth = 0;
  for (let j = k + 1; j < t.length; j++) {
    const p = t[j] as Token;
    if (p.kind !== 'punct') continue;
    if (p.text === '<') depth++;
    else if (p.text === '<<') depth += 2;
    else if (/^>+$/.test(p.text)) {
      depth -= p.text.length;
      if (depth <= 0) return depth === 0 && isP(t[j + 1], '(') ? j + 1 : -1;
    } else if (p.text === ';') return -1;
  }
  return -1;
}

/** Every use of `z.<member>` that is not on the allow-list, and every method down its call chain that is not. */
export function zodUses(t: readonly Token[]): { tok: Token; text: string }[] {
  const out: { tok: Token; text: string }[] = [];
  for (let k = 0; k < t.length; k++) {
    const z = t[k] as Token;
    if (!isIdent(z, 'z') || isP(t[k - 1], '.') || isP(t[k - 1], '?.')) continue;
    if (isP(t[k + 1], '[')) out.push({ tok: z, text: 'z[...]' });
    if (!isP(t[k + 1], '.')) continue;
    const member = t[k + 2];
    let end = k + 2;
    if (member?.kind !== 'id') out.push({ tok: z, text: 'z[...]' });
    else if (member.text === 'iso') {
      end = k + 4;
      const sub = t[k + 4]?.text ?? '';
      if (!isP(t[k + 3], '.') || !ZOD_ISO.has(sub)) out.push({ tok: member, text: `z.iso.${sub}` });
    } else if (!ZOD_MEMBERS.has(member.text)) out.push({ tok: member, text: `z.${member.text}` });
    let j = end + 1;
    while (isP(t[j], '(')) {
      j = closeOf(t, j) + 1;
      const dot = t[j];
      const method = t[j + 1];
      if (!(isP(dot, '.') || isP(dot, '?.')) || method?.kind !== 'id') break;
      if (!ZOD_METHODS.has(method.text)) out.push({ tok: method, text: `.${method.text}` });
      j += 2;
    }
  }
  return out;
}

/**
 * The BODY_MEMBERS keys of a destructuring DECLARATION (`const|let|var { ... } = value`, nested patterns included):
 * `const { body } = res`, `const { json: j } = res`. A key is an identifier right after `{` or `,`. A parameter pattern
 * cannot be told from an object literal and is not seen.
 */
export function destructuredBodyKeys(t: readonly Token[]): Token[] {
  const out: Token[] = [];
  for (let k = 0; k < t.length - 1; k++) {
    if (!(isIdent(t[k], 'const') || isIdent(t[k], 'let') || isIdent(t[k], 'var')) || !isP(t[k + 1], '{')) continue;
    let depth = 0;
    let end = k + 1;
    for (; end < t.length; end++) {
      if (isP(t[end], '{')) depth++;
      else if (isP(t[end], '}') && --depth === 0) break;
    }
    if (!isP(t[end + 1], '=')) continue;
    for (let j = k + 2; j < end; j++) {
      const key = t[j] as Token;
      if (key.kind === 'id' && BODY_MEMBERS.has(key.text) && (isP(t[j - 1], '{') || isP(t[j - 1], ',')) && !isP(t[j + 1], '.')) out.push(key);
    }
  }
  return out;
}

/** A file under src/schemas/ may import only `zod` and other files under src/schemas/ (the helper road is closed here). */
export function schemaImportOk(file: string, spec: string): boolean {
  if (spec === 'zod') return true;
  return intoSchemas(file, spec);
}

/** Assignment operators: with a member expression on the left they WRITE (`a.b = x`, `a.b += x`). */
const ASSIGN_OPS = new Set(['=', '+=', '-=', '*=', '/=', '%=', '**=', '<<=', '>>=', '>>>=', '&=', '|=', '^=', '&&=', '||=', '??=']);
/** Member names that mutate their receiver: none may be on the allow-list of a schema file (a test pins it). */
export const MUTATING_MEMBERS: readonly string[] = ['push', 'pop', 'shift', 'unshift', 'splice', 'sort', 'reverse', 'fill', 'copyWithin', 'assign', 'defineProperty', 'defineProperties', 'setPrototypeOf', 'set', 'add', 'delete', 'clear'];

export function specifierKind(file: string, spec: string): 'import-outside-src' | 'import-ext' | 'import-bare' | null {
  if (spec.startsWith('./') || spec.startsWith('../')) {
    const resolved = posix.normalize(posix.join(posix.dirname(file), spec));
    if (resolved.startsWith('..')) return 'import-outside-src';
    return resolved.endsWith('.ts') ? null : 'import-ext';
  }
  return BARE_ALLOW.includes(spec) ? null : 'import-bare';
}

/** R1: every `z.<member>` outside src/schemas/ whose member is not a type member (ZOD_TYPE_MEMBERS), and `z[...]`. */
export function zodValueUses(t: readonly Token[]): { tok: Token; text: string }[] {
  const out: { tok: Token; text: string }[] = [];
  for (let k = 0; k < t.length; k++) {
    const z = t[k] as Token;
    if (!isIdent(z, 'z') || isP(t[k - 1], '.') || isP(t[k - 1], '?.')) continue;
    if (isP(t[k + 1], '[')) out.push({ tok: z, text: 'z[...]' });
    if (!isP(t[k + 1], '.')) continue;
    const member = t[k + 2];
    if (member?.kind !== 'id' || !ZOD_TYPE_MEMBERS.has(member.text)) out.push({ tok: z, text: `z.${member?.text ?? '[...]'}` });
  }
  return out;
}

export interface SchemaUse { readonly tok: Token | undefined; readonly rule: 'schema-use' | 'schema-import' | 'schema-form'; readonly text: string }

/** Does the specifier, written in `file` (relative to src/), name a path under src/schemas/? */
export function intoSchemas(file: string, spec: string): boolean {
  if (!spec.startsWith('./') && !spec.startsWith('../')) return false;
  const resolved = posix.normalize(posix.join(posix.dirname(file), spec));
  return resolved === 'schemas' || resolved.startsWith('schemas/');
}

const HOW = 'a schema is used as written in src/schemas/: to change it, change it there (R2/R3 in test/guard.test.ts)';
const isBoundary = (t: Token | undefined): boolean => isP(t, ',') || isP(t, '}');

/**
 * Does `spec`, written in `file` (relative to src/), name the package's own public barrel src/index.ts? `./index.ts`,
 * `../index.ts`, `.`, `./`, `./index`, however it is spelled. index.ts is the OUTSIDE surface: inside, a file imports
 * from where a thing is defined.
 */
export function isSelfBarrel(file: string, spec: string): boolean {
  if (spec !== '.' && spec !== '..' && !spec.startsWith('./') && !spec.startsWith('../')) return false;
  const resolved = posix.normalize(posix.join(posix.dirname(file), spec)).replace(/\/$/, '');
  return ['.', 'index', 'index.ts', 'index.mts', 'index.cts', 'index.tsx', 'index.js'].includes(resolved);
}

/** The two names whose every position is checked outside request.ts and parse.ts (the files that define and forward them). */
export const PINNED_NAMES: ReadonlySet<string> = new Set(['request', 'parseResponse']);

/**
 * `request` and `parseResponse`, in every file but the two that define / forward them, may appear ONLY (a) in an import under
 * their own name (an alias, in either direction, is a finding), in src/index.ts also in its `export { } from` list; and
 * (b) as a CALL: `request(` or `request<balanced type arguments>(`, not after a dot. Assigned, passed on, wrapped, `.call` /
 * `.apply` / `.bind`, a key, a declaration of the same name, `typeof request`, re-exported from another file: all findings.
 */
export function pinnedNameUses(file: string, t: readonly Token[]): { tok: Token; text: string }[] {
  const out: { tok: Token; text: string }[] = [];
  if (SCHEMA_FORWARDERS.includes(file)) return out;
  const inClause = new Map<number, 'import' | 'export-from' | 'export-list'>();
  for (let k = 0; k < t.length; k++) {
    const tok = t[k] as Token;
    if (tok.kind !== 'id' || (tok.text !== 'import' && tok.text !== 'export') || isP(t[k - 1], '.') || isP(t[k - 1], '?.')) continue;
    const isImport = tok.text === 'import';
    if (isImport && (isP(t[k + 1], '(') || isP(t[k + 1], '.'))) continue;
    let end = -1;
    let kind: 'import' | 'export-from' | 'export-list' = isImport ? 'import' : 'export-from';
    const open = t.findIndex((x, i) => i > k && i <= k + 3 && isP(x, '{'));
    if (!isImport && open < 0 && !isP(t[k + 1], '*') && !(isIdent(t[k + 1], 'type') && isP(t[k + 2], '*'))) continue;
    if (open >= 0) {
      const close = closeBrace(t, open);
      if (isIdent(t[close + 1], 'from') && t[close + 2]?.kind === 'str') end = close + 2;
      else if (isImport) end = close;
      else { end = close; kind = 'export-list'; }
    } else {
      for (let j = k + 1; j < t.length; j++) if (t[j]?.kind === 'str') { end = j; break; }
    }
    if (end < 0) continue;
    for (let x = k; x <= end; x++) inClause.set(x, kind);
  }
  const how = 'a schema reaches `request` / `parseResponse` only as the literal call written at each endpoint (README, "Adding an endpoint", step 6)';
  for (let k = 0; k < t.length; k++) {
    const tok = t[k] as Token;
    if (tok.kind !== 'id' || !PINNED_NAMES.has(tok.text)) continue;
    const kind = inClause.get(k);
    if (kind !== undefined) {
      const aliased = isIdent(t[k - 1], 'as') || isIdent(t[k + 1], 'as');
      if (aliased) out.push({ tok, text: `${tok.text} imported, exported or bound under another name (an alias): ${how}` });
      else if (kind === 'export-list') out.push({ tok, text: `${tok.text} exported from this file: ${how}` });
      else if (kind === 'export-from' && file !== SCHEMA_REEXPORT_FILE) out.push({ tok, text: `${tok.text} re-exported from a file other than src/${SCHEMA_REEXPORT_FILE}: ${how}` });
      continue;
    }
    const afterDot = isP(t[k - 1], '.') || isP(t[k - 1], '?.');
    if (afterDot || isIdent(t[k - 1], 'function') || callOpen(t, k) < 0) out.push({ tok, text: `${tok.text} used other than as a call \`${tok.text}(\` or \`${tok.text}<T>(\` (assigned, passed on, wrapped, .call/.apply/.bind, a key, a member, a declaration): ${how}` });
  }
  return out;
}

/** Files in which `request` may be called in any shape: it is defined there (request.ts) or forwarded there (parse.ts); schemas never call it. src/index.ts is NOT here: it is checked by `src-content` (re-exports only). */
export const SHAPE_EXEMPT: readonly string[] = ['request.ts', 'parse.ts'];
/** The files `src-content` does not read: they define or forward `request`; src/schemas/ is read by the schema rules. */
export const CONTENT_EXEMPT: readonly string[] = ['request.ts', 'parse.ts'];

export interface EndpointRange { readonly name: string; /** The token of the name where it is declared. */ readonly nameAt: number; readonly from: number; readonly to: number }

/**
 * From just after a function's parameter list: the index of the `{` that opens its BODY, skipping a return-type annotation
 * (`: Promise<ParseResult<{ readonly id: number }>>`, `: { a: number }`, `: A & { b: 1 }`: a `{` inside angle brackets, or right
 * after `:`, `&`, `|`, `<`, `,` or `=>`, is a type literal and is skipped whole). -1 when there is no body (an overload).
 */
export function bodyOpen(t: readonly Token[], from: number): number {
  let angle = 0;
  let paren = 0;
  for (let x = from; x < t.length; x++) {
    const q = t[x] as Token;
    if (q.kind !== 'punct') continue;
    if (q.text === '<') angle++;
    else if (q.text === '<<') angle += 2;
    else if (/^>+$/.test(q.text)) angle = Math.max(0, angle - q.text.length);
    else if (q.text === '(' || q.text === '[') paren++;
    else if (q.text === ')' || q.text === ']') paren--;
    else if (q.text === '{') {
      const prev = t[x - 1];
      const typeLiteral = angle > 0 || paren > 0 || (prev !== undefined && prev.kind === 'punct' && [':', '&', '|', '<', ',', '=>'].includes(prev.text));
      if (!typeLiteral) return x;
      x = closeBrace(t, x);
    } else if (q.text === ';' && angle === 0 && paren === 0) return -1;
  }
  return -1;
}

/**
 * ENDPOINT SHAPE (rule `endpoint-shape`). In every src/ file but SHAPE_EXEMPT and src/schemas/, a call of `request` is legal in
 * exactly two places, both at the top level of the module and both exported: (a) the WHOLE body of a function declaration,
 * `export function f(...) { return request(...); }` (no async, nothing before or after the return; redundant parentheses around
 * the call are fine, and so is a return type with braces in it), and (b) the whole expression of an arrow,
 * `export const f = (...) => request(...);`. So an endpoint is a pure description: arguments in, the result of
 * `request` out, untouched. No `await`, `.then`, variable, `try` or conditional around or after it; no call inside an object
 * literal, a class, a nested function or a callback. What a response needs is done by the CALLER, which sees the typed result.
 * Returns the tokens of every other `request` call, and the ranges of the legal ones (the endpoints of the file). The structure
 * is read at the lexer level: top-level statements by depth.
 */
export function endpointShapes(file: string, t: readonly Token[]): { uses: { tok: Token; text: string }[]; endpoints: EndpointRange[] } {
  const out: { tok: Token; text: string }[] = [];
  const endpoints: EndpointRange[] = [];
  if (SHAPE_EXEMPT.includes(file) || file.startsWith('schemas/')) return { uses: out, endpoints };
  const legal = new Set<number>();
  const isCallAt = (k: number): boolean => isIdent(t[k], 'request') && callOpen(t, k) >= 0 && !isP(t[k - 1], '.') && !isP(t[k - 1], '?.') && !isIdent(t[k - 1], 'function');
  /** The index of the token after the call `request(...)` at `k`, else -1. */
  const callEnd = (k: number): number => (isCallAt(k) ? closeOf(t, callOpen(t, k)) + 1 : -1);
  /** The expression starting at `x` is `request(...)` inside any number of redundant parentheses: where the call is, and the token after the whole expression. */
  const wholeCall = (x: number): { at: number; end: number } | null => {
    let n = 0;
    let a = x;
    while (isP(t[a], '(')) { a++; n++; }
    const e = callEnd(a);
    if (e < 0) return null;
    let end = e;
    for (let i = 0; i < n; i++) { if (!isP(t[end], ')')) return null; end++; }
    return { at: a, end };
  };
  let depth = 0;
  let start = 0; // the first token of the statement being read
  for (let j = 0; j < t.length; j++) {
    const p = t[j] as Token;
    if (isP(p, '(') || isP(p, '[') || isP(p, '{')) { depth++; continue; }
    if (isP(p, ')') || isP(p, ']') || isP(p, '}')) { depth--; if (depth === 0 && isP(p, '}')) start = j + 1; continue; }
    if (depth !== 0) continue;
    if (isP(p, ';')) { start = j + 1; continue; }
    const exported = isIdent(t[j - 1], 'export');
    if (isIdent(p, 'function') && exported) {
      // export function name<...>(...): R { return request(...); }
      let x = j + 2;
      if (isP(t[x], '<')) { let d = 0; for (; x < t.length; x++) { const q = t[x] as Token; if (q.kind !== 'punct') continue; if (q.text === '<') d++; else if (q.text === '<<') d += 2; else if (/^>+$/.test(q.text)) { d -= q.text.length; if (d <= 0) { x++; break; } } } }
      if (!isP(t[x], '(')) continue;
      const open = bodyOpen(t, closeOf(t, x) + 1);
      if (open < 0) continue;
      const end = closeBrace(t, open);
      const w = isIdent(t[open + 1], 'return') ? wholeCall(open + 2) : null;
      if (w !== null && isP(t[w.end], ';') && w.end + 1 === end) { legal.add(w.at); endpoints.push({ name: (t[j + 1] as Token).text, nameAt: j + 1, from: j - 1, to: end }); }
    } else if (isP(p, '=>')) {
      // export const name[: T] = (...)[: R] => request(...);   (the head of the statement is read back to its start)
      const head = isIdent(t[start], 'export') && isIdent(t[start + 1], 'const');
      const w = wholeCall(j + 1);
      if (head && w !== null && (isP(t[w.end], ';') || w.end >= t.length)) { legal.add(w.at); endpoints.push({ name: (t[start + 2] as Token).text, nameAt: start + 2, from: start, to: w.end }); }
    }
  }
  const how = 'an endpoint is `export function f(...) { return request(...); }` or `export const f = (...) => request(...);` at the top level of the module, and nothing else: no await, .then, variable, try or conditional around or after it, no call in an object, a class, a nested function or a callback. If the return type has braces in it, name the return type (`type Row = { ... }`, then `Promise<ParseResult<Row>>`). What a response needs is done by the caller, which sees the typed result (README, "Adding an endpoint", step 6)';
  for (let k = 0; k < t.length; k++) if (isCallAt(k) && !legal.has(k)) out.push({ tok: t[k] as Token, text: `request( is called other than as the whole body of a top-level exported function (\`return request(...);\`) or arrow: ${how}` });
  return { uses: out, endpoints };
}

export function endpointShapeUses(file: string, t: readonly Token[]): { tok: Token; text: string }[] {
  return endpointShapes(file, t).uses;
}

/** The names of the endpoints a file declares (every exported function whose whole body is `return request(...)`). */
export const endpointNamesOf = (file: string, source: string): string[] => endpointShapes(file, lex(source)).endpoints.map((e) => e.name);

/**
 * WHAT SRC FILES MAY CONTAIN (rule `src-content`), so that nothing in src/ can sit between an endpoint and its caller:
 *  - src/index.ts holds ONLY `export ... from '...'` and `export type ... from '...'` statements (and comments).
 *  - in every other file but request.ts, parse.ts and src/schemas/ an exported function is an ENDPOINT (its whole body is
 *    `return request(...)`, rule `endpoint-shape`) or a PURE HELPER that never produces a response: no USE of an endpoint of the
 *    package (`endpoints`: every exported function, in any src/ file, whose body is `return request(...)`): a binding this file
 *    IMPORTS as a value from a relative path under an endpoint's name may not be called, passed, assigned, returned or exported
 *    (a type-only import and every other occurrence of the word are clean), and an endpoint declared in the file may not be called
 *    in it; there is no scope tracking, the import is the anchor. No `await`,
 *    `async`, `.then(`, `.catch(`, `.finally(`, `new Promise`, `Promise.`. These are read in the WHOLE file, so a private
 *    function that an exported one calls is covered as well.
 * A consumer who wants `getInvoiceTidy` writes it in THEIR code, where the typed result is visible.
 */
export function srcContentUses(file: string, t: readonly Token[], endpoints: ReadonlySet<string>, own: readonly EndpointRange[]): { tok: Token; text: string }[] {
  const out: { tok: Token; text: string }[] = [];
  if (file.startsWith('schemas/') || CONTENT_EXEMPT.includes(file)) return out;
  if (file === 'index.ts') {
    let k = 0;
    while (k < t.length) {
      let x = k + 1;
      let ok = isIdent(t[k], 'export');
      if (ok && isIdent(t[x], 'type') && (isP(t[x + 1], '{') || isP(t[x + 1], '*'))) x++;
      if (ok && isP(t[x], '{')) x = closeBrace(t, x) + 1;
      else if (ok && isP(t[x], '*')) { x++; if (isIdent(t[x], 'as') && t[x + 1]?.kind === 'id') x += 2; } else ok = false;
      ok = ok && isIdent(t[x], 'from') && t[x + 1]?.kind === 'str';
      if (ok) { x += 2; if (isP(t[x], ';')) x++; k = x; continue; }
      out.push({ tok: t[k] as Token, text: 'src/index.ts holds only `export ... from \'...\'` and `export type ... from \'...\'` statements: a function, a constant or an import written here is code no endpoint test covers; put it in a file next to endpoints.ts and re-export it (README, "Adding an endpoint", step 6)' });
      let d = 0;
      for (x = k + 1; x < t.length; x++) {
        const q = t[x] as Token;
        if (isP(q, '(') || isP(q, '[') || isP(q, '{')) d++;
        else if (isP(q, ')') || isP(q, ']') || isP(q, '}')) d--;
        else if (d === 0 && isP(q, ';')) { x++; break; } else if (d === 0 && isIdent(q, 'export')) break;
      }
      k = x;
    }
    return out;
  }
  const clause = new Set<number>();
  for (let k = 0; k < t.length; k++) {
    if ((!isIdent(t[k], 'import') && !isIdent(t[k], 'export')) || isP(t[k - 1], '.')) continue;
    const open = t.findIndex((x, i) => i > k && i <= k + 3 && isP(x, '{'));
    const from = open >= 0 ? closeBrace(t, open) + 1 : isIdent(t[k], 'import') && isP(t[k + 1], '*') ? k + 4 : k + 1; // `import * as ns from '...'`
    const end = isIdent(t[from], 'from') && t[from + 1]?.kind === 'str' ? from + 1 : isIdent(t[k], 'import') && t[k + 1]?.kind === 'str' ? k + 1 : -1;
    if (end >= 0) for (let x = k; x <= end; x++) clause.add(x);
  }
  const decl = new Set(own.map((e) => e.nameAt));
  const { bound, spaces } = endpointImports(t, endpoints);
  for (const e of own) bound.delete(e.name); // a file cannot both import and declare one name: the declaration is the endpoint here
  const why = 'src/ holds endpoints (`return request(...)`) and pure helpers that never produce a response; code between an endpoint and its caller belongs in the caller, which sees the typed result (README, "Adding an endpoint", step 6)';
  for (let k = 0; k < t.length; k++) {
    const tok = t[k] as Token;
    if (tok.kind !== 'id' || clause.has(k)) continue;
    const afterDot = isP(t[k - 1], '.') || isP(t[k - 1], '?.');
    if (!afterDot && (tok.text === 'await' || tok.text === 'async')) out.push({ tok, text: `\`${tok.text}\` in src/: ${why}` });
    else if (afterDot && (tok.text === 'then' || tok.text === 'catch' || tok.text === 'finally') && isP(t[k + 1], '(')) out.push({ tok, text: `\`.${tok.text}(\` in src/: ${why}` });
    else if (!afterDot && tok.text === 'Promise' && (isIdent(t[k - 1], 'new') || isP(t[k + 1], '.'))) out.push({ tok, text: `\`Promise\` used as a value in src/: ${why}` });
    else if (!afterDot && tok.kind === 'id' && !isKeyPosition(t, k)) {
      // The endpoint-REFERENCE branch, anchored on the IMPORT (no scope tracking: a word is an endpoint only where this file got it from
      // an endpoint file, or declared it itself): a binding imported as a value, by a relative path, under a name that is an endpoint of the
      // package (an alias is followed, `import type` and `{ type x }` are not bindings of a value), may not be called, passed, assigned,
      // returned or exported; `ns.name` of a namespace import is the same; an endpoint DECLARED in this file may not be CALLED here.
      // Every other occurrence of the word (a parameter, a local, a key, a type member, a destructuring) is clean,
      // except a CALL of the word in the file that declares the endpoint, and a relative import under an endpoint's name.
      if (bound.has(tok.text) && !isIdent(t[k - 1], 'typeof')) out.push({ tok, text: `\`${tok.text}\` is an endpoint imported from another file and is used as a value or called in src/: ${why}` });
      else if (own.some((e) => e.name === tok.text) && !decl.has(k) && !isIdent(t[k - 1], 'function') && callOpen(t, k) >= 0) out.push({ tok, text: `\`${tok.text}\` is an endpoint declared in this file and is called here: ${why}` });
      else if (spaces.has(tok.text) && !(isP(t[k + 1], '.') || isP(t[k + 1], '?.')) && !isIdent(t[k - 1], 'typeof')) out.push({ tok, text: `\`${tok.text}\` is a namespace import of endpoints and is used as a value in src/: ${why}` });
    }
    if (!afterDot && spaces.has(tok.text) && (isP(t[k + 1], '.') || isP(t[k + 1], '?.')) && endpoints.has(t[k + 2]?.text ?? '') && t[k + 2]?.kind === 'id') out.push({ tok, text: `\`${tok.text}.${t[k + 2]?.text}\` is an endpoint imported from another file and is used in src/: ${why}` });
  }
  return out;
}

/** A name that is a KEY here and not a reference: `{ name: v }`, a type member `name: T` / `name?: T`, a parameter `name: T` (but `c ? name : x` is a reference). */
function isKeyPosition(t: readonly Token[], k: number): boolean {
  if (isP(t[k + 1], ':') && !isP(t[k - 1], '?')) return true;
  return isP(t[k + 1], '?') && isP(t[k + 2], ':') && !isP(t[k - 1], '?');
}

/** The value bindings an import statement brings in by a RELATIVE path whose imported name is in `endpoints` (local names), and the local names of relative namespace imports (`import * as ns`). `import type` and `{ type x }` bind no value. */
function endpointImports(t: readonly Token[], endpoints: ReadonlySet<string>): { bound: Set<string>; spaces: Set<string> } {
  const bound = new Set<string>();
  const spaces = new Set<string>();
  for (let k = 0; k < t.length; k++) {
    if (!isIdent(t[k], 'import') || isP(t[k - 1], '.')) continue;
    let x = k + 1;
    if (isIdent(t[x], 'type') && (isP(t[x + 1], '{') || isP(t[x + 1], '*') || (t[x + 1]?.kind === 'id' && !isIdent(t[x + 1], 'from')))) continue;
    const from = t.findIndex((q, i) => i > k && isIdent(q, 'from') && t[i + 1]?.kind === 'str');
    if (from < 0 || from > k + 400) continue;
    if (!(t[from + 1]?.raw ?? '').startsWith('.')) continue;
    if (isP(t[x], '*') && isIdent(t[x + 1], 'as') && t[x + 2]?.kind === 'id') { spaces.add(t[x + 2]?.text ?? ''); continue; }
    const open = t.findIndex((q, i) => i >= x && i < from && isP(q, '{'));
    if (open < 0) continue;
    const close = closeBrace(t, open);
    x = open + 1;
    while (x < close) {
      let y = x;
      while (y < close && !isP(t[y], ',')) y++;
      const part = t.slice(x, y).filter((q) => q.kind === 'id');
      const isType = isIdent(part[0], 'type') && part.length >= 2 && !(part.length === 2 && isIdent(part[1], 'as'));
      if (!isType && part.length > 0) {
        const imported = (part[0] as Token).text;
        const local = part.length >= 3 && isIdent(part[1], 'as') ? (part[2] as Token).text : imported;
        if (endpoints.has(imported)) bound.add(local);
      }
      x = y + 1;
    }
  }
  return { bound, spaces };
}

/**
 * request.ts and parse.ts are exempt from `src-content` (they DEFINE `request` and forward `parseResponse`), so an endpoint-like function
 * written in one of them would be seen by the run-time probe only. The one part of that rule that makes sense for them: each may export
 * ONLY the names pinned here, the ones it exports today (rule `export-pin`). A new exported function, constant or type there is a finding:
 * write it in a file of its own, next to endpoints.ts, where `src-content` reads it. Adding a name here is a diff in this file with a reason.
 */
export const EXPORT_PINS: Readonly<Record<string, readonly string[]>> = {
  'request.ts': ['ClientConfig', 'FetchInit', 'FetchLike', 'HttpMethod', 'JsonValue', 'MAX_TIMEOUT_MS', 'NoContentSpec', 'RequestSpec', 'request'],
  'parse.ts': ['ParseContext', 'ResponseLike', 'classifyAbort', 'parseNoContent', 'parseResponse'],
};

/** Every name a file exports (`export function f`, `export const a`, `export interface I`, `export type T`, `export { a, b as c }`, `export default`, `export * from` as `*`). */
export function exportedNames(t: readonly Token[]): { name: string; tok: Token }[] {
  const out: { name: string; tok: Token }[] = [];
  for (let k = 0; k < t.length; k++) {
    const tok = t[k] as Token;
    if (!isIdent(tok, 'export') || isP(t[k - 1], '.') || isP(t[k - 1], '?.')) continue;
    let x = k + 1;
    if (isIdent(t[x], 'default')) { out.push({ name: 'default', tok }); continue; }
    if (isIdent(t[x], 'type') && (isP(t[x + 1], '{') || isP(t[x + 1], '*'))) x++;
    if (isP(t[x], '*')) { out.push({ name: '*', tok }); continue; }
    if (isP(t[x], '{')) {
      const close = closeBrace(t, x);
      let from = x + 1;
      for (let j = x + 1; j <= close; j++) {
        if (!isP(t[j], ',') && j !== close) continue;
        const ids = t.slice(from, j).filter((q) => q.kind === 'id' && !(isIdent(q, 'type') && q === t[from] && t.slice(from, j).length > 1 && !isIdent(t[from + 1], 'as')));
        const lastId = ids[ids.length - 1];
        if (lastId !== undefined) out.push({ name: lastId.text, tok: lastId });
        from = j + 1;
      }
      continue;
    }
    while (isIdent(t[x], 'declare') || isIdent(t[x], 'async') || isIdent(t[x], 'abstract')) x++;
    const kw = t[x];
    if (kw?.kind === 'id' && ['function', 'const', 'let', 'var', 'class', 'interface', 'type', 'enum', 'namespace'].includes(kw.text)) {
      let n = x + 1;
      if (isP(t[n], '*')) n++;
      if (t[n]?.kind === 'id') out.push({ name: (t[n] as Token).text, tok: t[n] as Token });
      else out.push({ name: '?', tok });
    } else out.push({ name: '?', tok });
  }
  return out;
}

export function exportPinUses(file: string, t: readonly Token[]): { tok: Token; text: string }[] {
  const pin = EXPORT_PINS[file];
  if (pin === undefined) return [];
  return exportedNames(t).filter((e) => !pin.includes(e.name)).map((e) => ({ tok: e.tok, text: `src/${file} exports \`${e.name}\`, which is not one of the names it exports today (${pin.join(', ')}): this file is exempt from \`src-content\`, so a function written here is seen by no rule; put it in a file next to endpoints.ts (README, "Adding an endpoint", step 6), or pin the name in EXPORT_PINS with a reason` }));
}

/** The `key: value` entries at the top level of the object literal that opens at `open`: the key's text and token, and the value's token range [from, to). A spread or a computed key makes the whole literal unreadable (null; R3 reports it). */
function literalEntries(t: readonly Token[], open: number): { key: string; keyTok: Token; from: number; to: number }[] | null {
  const close = closeBrace(t, open);
  const out: { key: string; keyTok: Token; from: number; to: number }[] = [];
  let x = open + 1;
  while (x < close) {
    const kt = t[x] as Token;
    if (isP(kt, '...') || isP(kt, '[')) return null;
    if (kt.kind !== 'id' && kt.kind !== 'str') return null;
    const key = kt.kind === 'str' ? (kt.raw ?? '') : kt.text;
    let from = x + 1;
    if (isP(t[x + 1], ':')) from = x + 2;
    let d = 0;
    let to = from;
    for (; to < close; to++) {
      const q = t[to] as Token;
      if (isP(q, '(') || isP(q, '[') || isP(q, '{')) d++;
      else if (isP(q, ')') || isP(q, ']') || isP(q, '}')) d--;
      else if (d === 0 && isP(q, ',')) break;
    }
    out.push({ key, keyTok: kt, from: isP(t[x + 1], ':') ? from : x + 1, to: isP(t[x + 1], ':') ? to : x + 1 });
    x = to + 1;
  }
  return out;
}

/**
 * ROUTES ARE CONSTANTS (rule `route-literal`). In the spec literal of every `request(` call outside request.ts and parse.ts,
 * `route` is ONE plain string literal (no template, no concatenation, no identifier: the values go in `params`, which the client
 * encodes), and its `{name}` placeholders and the keys of the `params` literal are the same set. R3 reads the same literal.
 */
export function routeUses(file: string, t: readonly Token[]): { tok: Token; text: string }[] {
  const out: { tok: Token; text: string }[] = [];
  if (SCHEMA_FORWARDERS.includes(file) || file.startsWith('schemas/')) return out;
  for (let k = 0; k < t.length; k++) {
    if (!isIdent(t[k], 'request') || isP(t[k - 1], '.') || isP(t[k - 1], '?.') || isIdent(t[k - 1], 'function')) continue;
    const open = callOpen(t, k);
    if (open < 0) continue;
    let d = 0;
    let j = open + 1;
    for (; j < t.length; j++) {
      const p = t[j] as Token;
      if (isP(p, '(') || isP(p, '[') || isP(p, '{')) d++;
      else if (isP(p, ')') || isP(p, ']') || isP(p, '}')) { if (d === 0) break; d--; } else if (d === 0 && isP(p, ',')) break;
    }
    if (!isP(t[j], ',') || !isP(t[j + 1], '{')) continue; // not a literal: R3 says so
    const entries = literalEntries(t, j + 1);
    if (entries === null) continue;
    const route = entries.find((e) => e.key === 'route');
    const params = entries.find((e) => e.key === 'params');
    if (route === undefined) continue;
    const v = t[route.from];
    if (route.to - route.from !== 1 || v === undefined || v.kind !== 'str') {
      out.push({ tok: route.keyTok, text: 'route is not one plain string literal (a template, a concatenation or a name builds the path by hand and skips the encoding): write `route: \'/invoices/{invoiceId}\'` and pass the value in `params` (README, "Adding an endpoint", step 6)' });
      continue;
    }
    const placeholders = [...(v.raw ?? '').matchAll(/\{([^{}]*)\}/g)].map((m) => m[1] ?? '');
    let keys: string[] = [];
    if (params !== undefined) {
      if (!isP(t[params.from], '{')) { out.push({ tok: params.keyTok, text: 'params is not an object literal written at the call: its keys must be the {placeholders} of route' }); continue; }
      const inner = literalEntries(t, params.from);
      if (inner === null) { out.push({ tok: params.keyTok, text: 'params holds a spread or a computed key: its keys must be the {placeholders} of route' }); continue; }
      keys = inner.map((e) => e.key);
    }
    for (const p of placeholders) if (!keys.includes(p)) out.push({ tok: route.keyTok, text: `route has the placeholder {${p}} and params has no key ${p} (README, "Adding an endpoint", step 6)` });
    for (const key of keys) if (!placeholders.includes(key)) out.push({ tok: (params ?? route).keyTok, text: `params has the key ${key} and route has no {${key}} placeholder (README, "Adding an endpoint", step 6)` });
  }
  return out;
}

/** The index of the `}` that closes the `{` at `open`, or t.length when unbalanced. */
function closeBrace(t: readonly Token[], open: number): number {
  let depth = 0;
  for (let j = open; j < t.length; j++) {
    if (isP(t[j], '{')) depth++;
    else if (isP(t[j], '}') && --depth === 0) return j;
  }
  return t.length;
}

/**
 * In a schema file: a MEMBER used as an assignment target by destructuring (`[b.currency] = [...]`, `({ c: b.currency } = x)`,
 * `for (b.currency of xs)`), which `schema-write` (an assignment operator right after a member) does not see. The first token of
 * each such chain. A declaration (`const [a] = ...`) holds identifiers only, so it never matches; a `: Type` annotation is skipped.
 */
export function destructuringMemberTargets(t: readonly Token[]): Token[] {
  const out: Token[] = [];
  const START = new Set(['[', '{', ',', ':', '...', '(']);
  const END = new Set([',', ']', '}', '=']);
  const chainsIn = (from: number, to: number): void => {
    for (let x = from; x < to; x++) {
      if (!isP(t[x], '.') && !isP(t[x], '?.')) continue;
      if (t[x - 1]?.kind !== 'id' || isP(t[x - 2], '.') || isP(t[x - 2], '?.')) continue; // only the first `.` of a chain
      let e = x + 1;
      while (t[e]?.kind === 'id' && (isP(t[e + 1], '.') || isP(t[e + 1], '?.'))) e += 2;
      if (t[e]?.kind !== 'id') continue;
      const before = t[x - 2];
      const after = t[e + 1];
      if (before !== undefined && before.kind === 'punct' && START.has(before.text) && after !== undefined && ((after.kind === 'punct' && END.has(after.text)) || isIdent(after, 'of') || isIdent(after, 'in'))) out.push(t[x - 1] as Token);
    }
  };
  for (let k = 0; k < t.length; k++) {
    const tok = t[k] as Token;
    if (isP(tok, '=') && (isP(t[k - 1], ']') || isP(t[k - 1], '}'))) {
      const closer = t[k - 1] as Token;
      const opener = closer.text === ']' ? '[' : '{';
      let depth = 0;
      let open = -1;
      for (let j = k - 1; j >= 0; j--) {
        if (isP(t[j], closer.text)) depth++;
        else if (isP(t[j], opener) && --depth === 0) { open = j; break; }
      }
      if (open < 0 || isP(t[open - 1], ':') || endsValue(t[open - 1])) continue; // a type annotation, or `x[...] =` (a computed member: refused elsewhere)
      chainsIn(open + 1, k - 1);
    }
    if (isIdent(tok, 'for') && !isP(t[k - 1], '.')) {
      let j = k + 1;
      if (isIdent(t[j], 'await')) j++;
      if (!isP(t[j], '(') || isIdent(t[j + 1], 'const') || isIdent(t[j + 1], 'let') || isIdent(t[j + 1], 'var')) continue;
      let depth = 0;
      for (let x = j; x < t.length; x++) {
        if (isP(t[x], '(') || isP(t[x], '[') || isP(t[x], '{')) depth++;
        else if (isP(t[x], ')') || isP(t[x], ']') || isP(t[x], '}')) { if (--depth === 0) break; }
        else if (depth === 1 && isP(t[x], ';')) break;
        else if (depth === 1 && (isIdent(t[x], 'of') || isIdent(t[x], 'in'))) { chainsIn(j + 1, x + 1); break; }
      }
    }
  }
  return out;
}

/** R2 and R3 for ONE file outside src/schemas/. See the header comment of this file for the exact forms. */
export function schemaUses(file: string, t: readonly Token[]): SchemaUse[] {
  const out: SchemaUse[] = [];
  const bindings = new Map<string, string>(); // local name -> imported name (every NON-type import from a schemas path)
  const skip = new Set<number>(); // tokens inside an import / export-from statement
  const exportLists: [number, number][] = []; // `export { a, b };` without `from`
  const find = (rule: SchemaUse['rule'], tok: Token | undefined, text: string): void => void out.push({ tok, rule, text });
  const forwarder = SCHEMA_FORWARDERS.includes(file);
  for (let k = 0; k < t.length; k++) {
    const tok = t[k] as Token;
    if (tok.kind !== 'id' || isP(t[k - 1], '.') || isP(t[k - 1], '?.')) continue;
    if (tok.text !== 'import' && tok.text !== 'export') continue;
    const isImport = tok.text === 'import';
    const n1 = t[k + 1];
    if (isImport && (isP(n1, '(') || isP(n1, '.'))) {
      if (isP(n1, '(') && t[k + 2]?.kind === 'str' && intoSchemas(file, t[k + 2]?.raw ?? '')) find('schema-import', tok, `a dynamic import of a schemas path: ${HOW}`);
      continue;
    }
    if (isImport && n1?.kind === 'str') { skip.add(k); skip.add(k + 1); continue; }
    const typeOnly = isIdent(n1, 'type') && (isP(t[k + 2], '{') || isP(t[k + 2], '*') || (isImport && t[k + 2]?.kind === 'id' && !isIdent(t[k + 2], 'from')));
    const j = typeOnly ? k + 2 : k + 1;
    if (!isImport && !isP(t[j], '{') && !isP(t[j], '*')) continue;
    let clauseEnd = j;
    let spec = -1;
    if (isP(t[j], '{')) {
      let depth = 0;
      for (; clauseEnd < t.length; clauseEnd++) {
        if (isP(t[clauseEnd], '{')) depth++;
        else if (isP(t[clauseEnd], '}') && --depth === 0) break;
      }
      if (isIdent(t[clauseEnd + 1], 'from') && t[clauseEnd + 2]?.kind === 'str') spec = clauseEnd + 2;
    } else {
      while (clauseEnd < t.length && !isP(t[clauseEnd], ';') && !(isIdent(t[clauseEnd], 'from') && t[clauseEnd + 1]?.kind === 'str')) clauseEnd++;
      if (isIdent(t[clauseEnd], 'from')) spec = clauseEnd + 1;
    }
    if (!isImport && spec < 0) { exportLists.push([j, clauseEnd]); continue; }
    for (let x = k; x <= (spec >= 0 ? spec : clauseEnd); x++) skip.add(x);
    if (spec < 0 || typeOnly || !intoSchemas(file, t[spec]?.raw ?? '')) continue;
    if (!isImport) {
      if (isP(t[j], '*')) find('schema-import', tok, `export * from a schemas path: ${HOW}`);
      else if (file !== SCHEMA_REEXPORT_FILE) find('schema-use', tok, `a schema binding re-exported outside src/${SCHEMA_REEXPORT_FILE}: ${HOW}`);
      continue;
    }
    if (!isP(t[j], '{') && !isP(t[j], '*')) find('schema-import', tok, `a default import from a schemas path: ${HOW}`);
    for (let x = j; x < clauseEnd; x++) if (isP(t[x], '*')) find('schema-import', t[x], `a namespace import of a schemas path: ${HOW}`);
    const open = t.slice(j, clauseEnd).findIndex((x) => isP(x, '{'));
    if (open < 0) continue;
    const groups: Token[][] = [[]];
    for (let x = j + open + 1; x < clauseEnd; x++) {
      if (isP(t[x], '}')) break;
      if (isP(t[x], ',')) groups.push([]);
      else (groups[groups.length - 1] as Token[]).push(t[x] as Token);
    }
    for (const g of groups) {
      if (g.length === 0) continue;
      if (isIdent(g[0], 'type') && g.length >= 2 && !isIdent(g[1], 'as')) continue; // `type X`: a type, not a schema
      const imported = (g[0] as Token).text;
      const local = g.length >= 3 && isIdent(g[1], 'as') ? (g[g.length - 1] as Token).text : imported;
      bindings.set(local, imported);
    }
  }
  const isBinding = (x: Token | undefined): x is Token => x !== undefined && x.kind === 'id' && bindings.has(x.text);
  const isPageOf = (x: Token | undefined): boolean => isBinding(x) && bindings.get(x.text) === 'pageOf';
  /** The `schema:` value at `v` is a binding, or `pageOf(` binding `)`: the indices of the tokens that make it, else null. */
  const schemaValue = (v: number): number[] | null => {
    const x = t[v];
    if (isBinding(x) && !isPageOf(x) && isBoundary(t[v + 1])) return [v];
    if (isPageOf(x) && isP(t[v + 1], '(') && isBinding(t[v + 2]) && !isPageOf(t[v + 2]) && isP(t[v + 3], ')') && isBoundary(t[v + 4])) return [v, v + 2];
    return null;
  };
  const allowed = new Set<number>();
  const formMsg = `a schema is a name imported from src/schemas, or pageOf(<such a name>), and nothing else: ${HOW}`;
  /** R3: the one place its findings are made (the live selftest disables R3 by replacing this line). */
  const r3 = (tok: Token | undefined, text: string): void => find('schema-form', tok, text);
  const specMsg = `the spec argument of request( must be an object literal written at the call (not a variable, a spread, a call, a conditional or a member): ${formMsg}`;
  /** R3 (a): the spec argument of the `request(` whose `(` is at `open`. */
  const specLiteral = (open: number, at: Token): void => {
    let depth = 0;
    let j = open + 1;
    for (; j < t.length; j++) {
      const p = t[j] as Token;
      if (isP(p, '(') || isP(p, '[') || isP(p, '{')) depth++;
      else if (isP(p, ')') || isP(p, ']') || isP(p, '}')) { if (depth === 0) break; depth--; }
      else if (depth === 0 && isP(p, ',')) break;
    }
    const start = j + 1;
    if (!isP(t[j], ',') || !isP(t[start], '{')) { r3(at, specMsg); return; }
    let d = 0;
    let entry = false;
    let end = t.length;
    let sawSchema = false;
    let noContent = false;
    for (let x = start; x < t.length; x++) {
      const p = t[x] as Token;
      const opens = isP(p, '(') || isP(p, '[') || isP(p, '{');
      const closes = isP(p, ')') || isP(p, ']') || isP(p, '}');
      if (d === 1 && entry) {
        entry = false;
        if (isP(p, '...')) r3(p, `a spread inside the spec literal of request(: ${specMsg}`);
        else if (isP(p, '[')) r3(p, `a computed key inside the spec literal of request(: ${specMsg}`);
        else if (p.kind === 'id' || p.kind === 'str') {
          const key = p.kind === 'str' ? (p.raw ?? '') : p.text;
          if (key === 'schema') {
            sawSchema = true;
            const v = isP(t[x + 1], ':') ? schemaValue(x + 2) : null;
            if (v !== null) v.forEach((i) => allowed.add(i));
            else r3(p, `the schema property of the spec of request( is not a schema binding or pageOf(<binding>) (a shorthand \`schema\` is not either): ${formMsg}`);
          } else if (key === 'expect' && isP(t[x + 1], ':') && t[x + 2]?.kind === 'str' && t[x + 2]?.raw === 'no-content' && isBoundary(t[x + 3])) noContent = true;
        }
      }
      if (opens) { d++; if (d === 1) entry = true; }
      else if (closes) { d--; if (d === 0) { end = x; break; } }
      else if (d === 1 && isP(p, ',')) entry = true;
    }
    if (!isP(t[end + 1], ',') && !isP(t[end + 1], ')')) r3(at, `the spec literal of request( is followed by something other than , or ): ${specMsg}`);
    if (!sawSchema && !noContent) r3(at, `the spec of request( has neither a schema property nor expect: 'no-content': ${formMsg}`);
  };
  for (let k = 0; k < t.length; k++) {
    const tok = t[k] as Token;
    const afterDotHere = isP(t[k - 1], '.') || isP(t[k - 1], '?.');
    const open = callOpen(t, k);
    if (!forwarder && isIdent(tok, 'request') && open >= 0 && !isIdent(t[k - 1], 'function') && !afterDotHere) specLiteral(open, tok);
    if (!forwarder && isIdent(tok, 'parseResponse') && open >= 0 && !isIdent(t[k - 1], 'function')) {
      const v = schemaValue(open + 1);
      if (v === null) r3(tok, `the first argument of parseResponse( is not a schema binding or pageOf(<binding>): ${formMsg}`);
      else v.forEach((i) => allowed.add(i));
    }
    if (forwarder && tok.kind === 'id') {
      const afterDot = isP(t[k - 1], '.') || isP(t[k - 1], '?.');
      if (tok.text === 'schema' && !afterDot) {
        const decl = isP(t[k + 1], ':') && isIdent(t[k + 2], 'S') && (isP(t[k + 3], ';') || isP(t[k + 3], ',') || isP(t[k + 3], ')'));
        const apply = file === 'parse.ts' && isP(t[k + 1], '.') && isIdent(t[k + 2], 'safeParse') && isP(t[k + 3], '(');
        if (!decl && !apply) find('schema-form', tok, `${file} may spell \`schema: S\` and, in parse.ts, \`schema.safeParse(\` and nothing else with this name: ${formMsg}`);
      }
      if (tok.text === 'schema' && afterDot) {
        const pass = file === 'request.ts' && isIdent(t[k - 2], 'spec') && isP(t[k - 3], '(') && isIdent(t[k - 4], 'parseResponse') && isP(t[k + 1], ',');
        if (!pass) find('schema-form', tok, `.schema may only be the first argument of parseResponse( in request.ts: ${formMsg}`);
      }
    }
  }
  for (let k = 0; k < t.length; k++) {
    const tok = t[k] as Token;
    if (!isBinding(tok) || skip.has(k) || isP(t[k - 1], '.') || isP(t[k - 1], '?.') || allowed.has(k)) continue;
    if (isIdent(t[k - 1], 'typeof')) continue;
    if (file === SCHEMA_REEXPORT_FILE && exportLists.some(([a, b]) => k > a && k < b)) continue;
    find('schema-use', tok, `${tok.text} is a schema binding used in a position other than \`schema: ${tok.text}\`, \`pageOf(${tok.text})\` or \`typeof ${tok.text}\`: ${HOW}`);
  }
  return out;
}

/**
 * Findings for one file. `file` is the path relative to src/, with forward slashes. `endpoints` is the set of endpoint names of the
 * WHOLE package (`auditTree` passes the union over its files); omitted, it is the endpoints of this file alone.
 */
export function scan(file: string, source: string, endpoints?: ReadonlySet<string>): Finding[] {
  const out: Finding[] = [];
  const t = lex(source);
  const add = (rule: string, tok: Token | undefined, text: string): void => void out.push({ rule, file, line: tok?.line ?? 0, text });
  const counts = { fetchCall: 0, textCall: 0, specBody: 0, jsonParse: 0, jsonStringify: 0 };
  const inSchemas = file.startsWith('schemas/');
  if (!inSchemas) {
    for (const u of zodValueUses(t)) add('zod-value', u.tok, `${u.text}: outside src/schemas/ zod is a type (z.output, z.ZodType, z.ZodError); build the schema in src/schemas/ and pass it by name`);
    for (const u of schemaUses(file, t)) add(u.rule, u.tok, u.text);
  }
  for (const u of pinnedNameUses(file, t)) add('pinned-name', u.tok, u.text);
  for (const u of routeUses(file, t)) add('route-literal', u.tok, u.text);
  for (const u of exportPinUses(file, t)) add('export-pin', u.tok, u.text);
  const shapes = endpointShapes(file, t);
  for (const u of shapes.uses) add('endpoint-shape', u.tok, u.text);
  for (const u of srcContentUses(file, t, endpoints ?? new Set(shapes.endpoints.map((e) => e.name)), shapes.endpoints)) add('src-content', u.tok, u.text);
  if (inSchemas) for (const tk of destructuringMemberTargets(t)) add('schema-write', tk, `${tk.text}.<member> is an assignment target of a destructuring: a schema file does not write to a value`);
  for (const u of zodUses(t)) add('zod-loose', u.tok, /(^|\.)(optional|exactOptional|nullish)$/.test(u.text) ? `${u.text}: ${OPTIONAL_MESSAGE}` : `${u.text} is not on the zod allow-list: add it to ZOD_MEMBERS / ZOD_METHODS in test/guard.test.ts with a reason`);
  for (const key of destructuredBodyKeys(t)) add('body-reader', key, `{ ${key.text} } destructured from a value: read a response body through parseResponse only`);
  let inModuleStmt = false;
  for (let k = 0; k < t.length; k++) {
    const tok = t[k] as Token;
    const prev = t[k - 1];
    const next = t[k + 1];
    const afterDot = isP(prev, '.') || isP(prev, '?.');
    // `globalThis.Number` is the global as much as the bare name: only another receiver makes a member of that name
    const isMember = afterDot && !GLOBAL_OBJECTS.has(t[k - 2]?.text ?? '');
    if (/@ts-|eslint-disable/.test(tok.raw ?? '')) add('directive', tok, tok.raw ?? '');
    if (tok.kind === 'id') {
      const name = tok.text;
      if (!afterDot && (name === 'import' || name === 'export')) {
        const n1 = next;
        const n2 = t[k + 2];
        inModuleStmt = isP(n1, '{') || isP(n1, '*') || (isIdent(n1, 'type') && (isP(n2, '{') || isP(n2, '*'))) || (name === 'import' && n1?.kind === 'id');
      }
      if (name === 'as' && !afterDot && !inModuleStmt && next?.kind !== 'punct') add('assertion-as', tok, 'as');
      if (name === 'as' && !afterDot && !inModuleStmt && isP(next, '(')) add('assertion-as', tok, 'as');
      if (name === 'any' && !afterDot) add('any', tok, name);
      if (name === 'unknown' && !UNKNOWN_FILES.includes(file)) add('unknown', tok, name);
      if (AMBIENT.has(name) && !afterDot) add('ambient', tok, name);
      if (name === 'fetch') {
        if (file !== 'request.ts') add('fetch-outside', tok, name);
        else if (isP(next, '(')) counts.fetchCall++;
      }
      if (afterDot && BODY_MEMBERS.has(name)) {
        if (name === 'text' && file === 'parse.ts' && isP(next, '(')) counts.textCall++;
        else if (name === 'body' && file === 'request.ts' && isIdent(t[k - 2], 'spec') && isP(prev, '.')) counts.specBody++;
        else add(name === 'json' ? 'json-call' : name === 'text' ? 'text-call' : 'body-reader', tok, `.${name}`);
      }
      if (afterDot && FLOAT_MEMBERS.has(name)) add('float', tok, `.${name}`);
      if (NUMBER_PARSERS.has(name)) add('float', tok, name);
      if (GLOBAL_COERCERS.has(name) && !isMember) add('float', tok, name);
      if (name === 'Number' && !isMember && !isP(next, '.')) add('float', tok, 'Number as a call, a value or a key');
      if (name === 'Number' && !isMember && isP(next, '.') && !NUMBER_MEMBERS.has(t[k + 2]?.text ?? '')) add('float', tok, `Number.${t[k + 2]?.text ?? ''}`);
      if (name === 'Math' && !isMember) add('float', tok, 'Math');
      if (name === 'JSON' && isP(next, '.')) {
        const m = t[k + 2]?.text;
        if (m === 'parse') { if (file === 'parse.ts') counts.jsonParse++; else add('json-parse', tok, 'JSON.parse'); }
        else if (m === 'stringify') { if (file === 'request.ts') counts.jsonStringify++; else add('json-stringify', tok, 'JSON.stringify'); }
      }
      if (afterDot && inSchemas && ZOD_BANNED.has(name)) add('zod-loose', tok, name);
      if (inSchemas && name === 'delete' && !afterDot) add('schema-write', tok, 'delete: a schema file does not write to a value (a refinement only reads and reports)');
      // After `z.` (and `z.iso.`) the member is checked by zodUses (layer 1); in a schema file any other member is layer 2.
      const zRooted = isIdent(t[k - 2], 'z') || (isIdent(t[k - 2], 'iso') && isIdent(t[k - 4], 'z'));
      if (afterDot && !zRooted && !ZOD_METHODS.has(name)) {
        if (inSchemas && !SCHEMA_NON_ZOD_MEMBERS.has(name)) add('zod-member', tok, name === 'optional' || name === 'exactOptional' || name === 'nullish' ? `.${name}: ${OPTIONAL_MESSAGE}` : `.${name} in a schema file is not a ZOD_METHODS entry or a SCHEMA_NON_ZOD_MEMBERS entry: a zod method that relaxes a schema (.catch, .default, .optional, .partial, .loose, .extend, .or, ...) is refused on ANY receiver, a named schema included; extend ZOD_METHODS (a zod method) or SCHEMA_NON_ZOD_MEMBERS (a plain value's member: a superRefine that reads \`value.amount\` needs \`amount\` listed) in test/guard.test.ts with a reason and a control`);
      }
    } else if (tok.kind === 'punct') {
      const p = tok.text;
      if (p === '[' && file.startsWith('schemas/') && endsValue(prev)) add('zod-member', tok, 'a computed member access `x[...]` in a schema file: a member name that is not written out cannot be checked against the allow-list');
      if (p === ';' || (p === '}' && false)) inModuleStmt = false;
      const memberBefore = prev?.kind === 'id' && (isP(t[k - 2], '.') || isP(t[k - 2], '?.'));
      if (inSchemas && ASSIGN_OPS.has(p) && memberBefore) add('schema-write', tok, `${p} on a member: a schema file does not write to a value (a refinement only reads and reports; the package never transforms)`);
      if (inSchemas && (p === '++' || p === '--') && (memberBefore || isP(t[k + 2], '.') || isP(t[k + 2], '?.'))) add('schema-write', tok, `${p} on a member: a schema file does not write to a value`);
      if (ARITH.has(p) && !(p === '*' && (isIdent(prev, 'import') || isIdent(prev, 'export')))) add('float', tok, p);
      if (BITWISE.has(p)) add('float', tok, p);
      const unary = prev === undefined || (prev.kind === 'punct' && !CLOSERS.has(prev.text) && prev.text !== '++' && prev.text !== '--') || (prev.kind === 'id' && KEYWORDS.has(prev.text)) || (prev.kind === 'tpl' && prev.opens === true);
      if (p === '+' && unary) add('float', tok, 'unary +');
      if (p === '-' && unary && (next?.kind === 'id' || isP(next, '('))) add('float', tok, 'unary -');
      if (p === '!' && endsValue(prev)) add('non-null', tok, '!');
      if (p === '<' && prev !== undefined && ((prev.kind === 'punct' && !CLOSERS.has(prev.text) && prev.text !== '>') || (prev.kind === 'id' && KEYWORDS.has(prev.text) && prev.text !== 'extends'))) add('assertion-angle', tok, '< (an angle-bracket assertion; a generic arrow `<T,>(v: T) => v` reads the same: write a `function` declaration for a generic helper)');
    } else if (tok.kind === 'str') {
      const spec = tok.raw ?? '';
      const viaFrom = isIdent(prev, 'from');
      const viaBare = isIdent(prev, 'import');
      const viaCall = isP(prev, '(') && (isIdent(t[k - 2], 'import') || isIdent(t[k - 2], 'require')) && !isP(t[k - 3], '.');
      if (viaFrom || viaBare || viaCall) { const kind = specifierKind(file, spec); if (kind !== null) add(kind, tok, spec); }
      if ((viaFrom || viaBare || viaCall) && isSelfBarrel(file, spec)) add('self-barrel-import', tok, `${spec}: src/index.ts is the package's outside surface; a file inside src/ imports from the file that defines the thing (a schema reaches an endpoint by its schemas path, R2)`);
      if (inSchemas && (viaFrom || viaBare || viaCall) && !schemaImportOk(file, spec)) add('schema-import-outside', tok, `${spec}: a schema file imports only from zod and from other files under src/schemas/ (a refinement or a helper written elsewhere is how a schema gets relaxed)`);
      if (viaCall && spec === 'zod' && !inSchemas) add('zod-value', tok, `a dynamic import of zod outside src/schemas/`);
      if (viaFrom && spec === 'zod') {
        let s0 = k - 2;
        while (s0 > 0 && !isIdent(t[s0], 'import') && !isIdent(t[s0], 'export')) s0--;
        const clause = t.slice(s0, k - 1).map((x) => x.text).join(' ');
        if (!['import { z }', 'import type { z }'].includes(clause)) add('zod-import', tok, `${clause} (only \`import { z } from 'zod'\` and \`import type { z } from 'zod'\` are accepted)`);
        else if (!inSchemas && clause !== 'import type { z }') add('zod-value', tok, `${clause}: outside src/schemas/ zod is imported with \`import type { z } from 'zod'\` or not at all`);
      }
      if (viaFrom || viaBare) inModuleStmt = false;
    }
  }
  if (file === 'request.ts' && counts.fetchCall !== 1) out.push({ rule: 'fetch-count', file, line: 0, text: `${counts.fetchCall} fetch( calls, exactly one expected` });
  if (file === 'parse.ts' && counts.textCall !== 1) out.push({ rule: 'text-count', file, line: 0, text: `${counts.textCall} .text( calls, exactly one expected` });
  if (file === 'parse.ts' && counts.jsonParse !== 1) out.push({ rule: 'json-parse-count', file, line: 0, text: `${counts.jsonParse} JSON.parse calls, exactly one expected` });
  if (file === 'request.ts' && counts.jsonStringify !== 1) out.push({ rule: 'json-stringify-count', file, line: 0, text: `${counts.jsonStringify} JSON.stringify calls, exactly one expected` });
  return out;
}

export function walkSources(root: string): { files: string[]; refused: string[] } {
  const files: string[] = [];
  const refused: string[] = [];
  const visit = (rel: string): void => {
    for (const e of readdirSync(join(root, rel), { withFileTypes: true })) {
      const key = rel === '' ? e.name : `${rel}/${e.name}`;
      if (e.isSymbolicLink()) refused.push(key);
      else if (e.isDirectory()) visit(key);
      else if (REFUSED_EXT.some((x) => e.name.toLowerCase().endsWith(x))) refused.push(key);
      else if (SOURCE_EXT.some((x) => e.name.endsWith(x))) files.push(key);
      else refused.push(key);
    }
  };
  visit('');
  return { files: files.sort(), refused: refused.sort() };
}

export function auditTree(root: string): { files: string[]; open: string[] } {
  const { files, refused } = walkSources(root);
  const open = refused.map((r) => `refused: ${r}`);
  const sources = new Map(files.map((f) => [f, readFileSync(join(root, f), 'utf8')] as const));
  const endpoints = new Set([...sources].flatMap(([f, src]) => endpointNamesOf(f, src)));
  for (const f of files) for (const x of scan(f, sources.get(f) ?? '', endpoints)) open.push(`${x.rule} ${x.file}:${x.line} ${x.text}`);
  return { files, open };
}

export const SHIPPED_SCRIPTS: Record<string, string> = { test: 'vitest run', typecheck: 'tsc -p tsconfig.json' };
export const REQUIRED_TESTS = ['parse.test.ts', 'request.test.ts', 'replay.test.ts', 'schemas.test.ts', 'schema-walk.test.ts', 'errors.test.ts', 'properties.test.ts', 'guard.test.ts', 'readme.test.ts', 'endpoints.test.ts'];

export function manifestProblems(pkg: unknown): string[] {
  const out: string[] = [];
  if (typeof pkg !== 'object' || pkg === null) return ['package.json is not an object'];
  const p = pkg as Record<string, unknown>;
  const scripts = (p['scripts'] ?? {}) as Record<string, unknown>;
  for (const [k, v] of Object.entries(SHIPPED_SCRIPTS)) if (scripts[k] !== v) out.push(`script ${k} must be exactly "${v}"`);
  for (const k of Object.keys(scripts)) if (!(k in SHIPPED_SCRIPTS)) out.push(`extra script ${k}`);
  const deps = p['dependencies'] as Record<string, unknown> | undefined;
  if (JSON.stringify(deps) !== JSON.stringify({ zod: 'catalog:' })) out.push('dependencies must be exactly { zod: "catalog:" }');
  for (const f of ['peerDependencies', 'optionalDependencies']) if (f in p) out.push(`${f} is not allowed`);
  for (const [k, v] of Object.entries((p['devDependencies'] ?? {}) as Record<string, unknown>)) if (v !== 'catalog:') out.push(`devDependency ${k} is not catalog:`);
  return out;
}

export const TSCONFIG_EXTENDS = '../../tsconfig.base.json';
export function tsconfigProblems(t: unknown): string[] {
  const out: string[] = [];
  const c = (t ?? {}) as Record<string, unknown>;
  if (c['extends'] !== TSCONFIG_EXTENDS) out.push(`tsconfig must extend ${TSCONFIG_EXTENDS}`);
  if ('compilerOptions' in c) out.push('tsconfig must not set compilerOptions');
  if ('files' in c) out.push('tsconfig must not list files');
  if (JSON.stringify(c['include']) !== JSON.stringify(['src', 'test'])) out.push('tsconfig must include exactly src and test');
  return out;
}
export const missingRequired = (have: readonly string[]): string[] => REQUIRED_TESTS.filter((n) => !have.includes(n));

/** The names a barrel exports as VALUES (`export { a, b as c } from ...`; `export type { ... }` is skipped). */
export function barrelValueNames(source: string): string[] {
  const t = lex(source);
  const out: string[] = [];
  for (let k = 0; k < t.length; k++) {
    if (!isIdent(t[k], 'export') || !isP(t[k + 1], '{')) continue;
    let last = '';
    for (let j = k + 2; j < t.length && !isP(t[j], '}'); j++) {
      if (isP(t[j], ',')) { if (last !== '') out.push(last); last = ''; } else if ((t[j] as Token).kind === 'id') last = (t[j] as Token).text;
    }
    if (last !== '') out.push(last);
  }
  return out;
}

const SRC = fileURLToPath(new URL('../src/', import.meta.url));
const PKG = fileURLToPath(new URL('../', import.meta.url));
const rulesAll = (src: string, file = 'x.ts'): string[] => scan(file, src).map((f) => f.rule);
/** The per-call rules only: the exactly-one count rules of parse.ts and request.ts are checked with rulesAll. */
// endpoint-shape has its own describe below: the samples that use `rules` are about the OTHER rules and may call request( in any shape.
const rules = (src: string, file = 'x.ts'): string[] => rulesAll(src, file).filter((r) => !r.endsWith('-count') && r !== 'endpoint-shape' && r !== 'src-content');

describe('the package source (every depth, every TypeScript extension) passes every rule', () => {
  it('there are source files to scan (control)', () => {
    const { files, refused } = walkSources(SRC);
    expect(files.length).toBeGreaterThanOrEqual(8);
    expect(files).toEqual(expect.arrayContaining(['parse.ts', 'request.ts', 'url.ts', 'schemas/account.ts']));
    expect(refused).toEqual([]);
  });
  it('every finding in src: none', () => {
    expect(auditTree(SRC).open).toEqual([]);
  });
  it('the tree walk: nested, .mts, JavaScript and symlink are covered (control)', () => {
    const d = mkdtempSync(join(tmpdir(), 'api-client-guard-'));
    try {
      mkdirSync(join(d, 'sub/deep'), { recursive: true });
      writeFileSync(join(d, 'ok.ts'), 'export const a = 1;\n');
      writeFileSync(join(d, 'sub/deep/x.ts'), 'export const b = Number("1");\n');
      writeFileSync(join(d, 'y.mts'), 'export const c = (x: string) => x.toFixed(2);\n');
      expect(auditTree(d).open.map((o) => o.split(' ')[1]).sort()).toEqual(['sub/deep/x.ts:1', 'y.mts:1']);
      writeFileSync(join(d, 'z.js'), 'export const z = 1;\n');
      symlinkSync(join(d, 'ok.ts'), join(d, 'link.ts'));
      expect(walkSources(d).refused).toEqual(['link.ts', 'z.js']);
    } finally {
      rmSync(d, { recursive: true, force: true });
    }
  });
});

describe('the rules, each shown on a sample (control: the clean sample is clean)', () => {
  it('a clean sample is clean', () => {
    expect(rules('import type { z } from "zod";\nimport type { A } from "./a.ts";\nexport { b as c } from "./b.ts";\nexport const f = (x: Array<number>, y: string | null): string => `${y}${x.length}`;\n')).toEqual([]);
  });
  it('the body is read in one place: fetch, .json(), .text(), JSON.parse, JSON.stringify and body readers', () => {
    expect(rules('const r = await fetch(u);')).toEqual(['fetch-outside']);
    expect(rules('const r = await globalThis.fetch(u);', 'request.ts')).toEqual(expect.arrayContaining(['ambient']));
    expect(rules('const x = await res.json();', 'request.ts')).toContain('json-call');
    expect(rules('const x = await res.json();', 'parse.ts')).toContain('json-call');
    expect(rules('const x = await res.text();', 'url.ts')).toEqual(['text-call']);
    expect(rules('const x = await res.arrayBuffer();')).toEqual(['body-reader']);
    expect(rules('const x = JSON.parse(s);', 'endpoints.ts')).toEqual(['json-parse']);
    expect(rules('const x = JSON.stringify(s);', 'parse.ts')).toContain('json-stringify');
  });
  it('exactly one reading call where it is allowed: zero or two is a finding', () => {
    const one = 'const a = await config.fetch(u, i); const s = JSON.stringify(b);';
    expect(rulesAll(one, 'request.ts')).toEqual([]);
    expect(rulesAll(`${one} const c = await config.fetch(u, i);`, 'request.ts')).toEqual(['fetch-count']);
    expect(rulesAll('const s = JSON.stringify(b);', 'request.ts')).toEqual(['fetch-count']);
    expect(rulesAll('const a = res.text(); const j = JSON.parse(a);', 'parse.ts')).toEqual([]);
    expect(rulesAll('const a = res.text(); const b = res.text(); const j = JSON.parse(a);', 'parse.ts')).toEqual(['text-count']);
    expect(rulesAll('const a = res.text();', 'parse.ts')).toEqual(['json-parse-count']);
  });
  it('no type assertions: as, angle brackets and non-null; import/export aliases are not assertions', () => {
    expect(rules('const a = b as Account;')).toEqual(['assertion-as']);
    expect(rules('const a = b as unknown as Account;', 'parse.ts')).toEqual(['assertion-as', 'assertion-as']);
    expect(rules('const a = b as const;')).toEqual(['assertion-as']); // `as const` is refused too: src needs none
    expect(rules('const a = <Account>b;')).toEqual(['assertion-angle']);
    expect(rules('const a = b!.c;')).toEqual(['non-null']);
    expect(rules('const a = f()!;')).toEqual(['non-null']);
    expect(rules('const a = b![0];')).toEqual(['non-null']);
    expect(rules('import type { z } from "zod";\nimport { a as b } from "./a.ts";\nexport { c as d };\nexport type { E as F } from "./e.ts";\n')).toEqual([]);
    expect(rules('import { a as b } from "./a.ts";\nconst x = y as Z;')).toEqual(['assertion-as']);
    expect(rules('const a = !b; const c = d !== e; const f = g != h; if (!i) { return !j; }')).toEqual([]);
    expect(rules('const a = new Array<number>(); const b = c < d; for (let i = 0; i < n; i++) {}')).toEqual([]);
  });
  it('no float coercion of a value: calls, members, Math, unary + and -, arithmetic, bitwise', () => {
    for (const code of ['Number(x)', 'parseFloat(x)', 'parseInt(x, 10)', 'String(x)', 'BigInt(x)', 'isNaN(x)', 'x.toFixed(2)', 'x.toString()', 'x.toLocaleString("en")', 'x.valueOf()', 'Math.round(x)', '+x', 'a * b', 'a / b', 'a % b', 'a ** b', 'a *= 2', '~x', 'a ^ b', 'a |= b', '-x', '-(x)']) {
      expect(rules(`const q = ${code};`), code).toContain('float');
    }
    expect(rules('const q = Number.isSafeInteger(x) ? `${x}` : null; const w = a - 1; const r = [1, -1]; const e = a + "b"; i++; j--;')).toEqual([]);
    expect(rules('const q = x +\n  y; const z = (a) + b;')).toEqual([]);
    expect(rules('// Number(x) and x.toFixed(2) in a comment\nconst s = "Number(x)"; const t = `Number(${1})`; const r = /a*b/;')).toEqual([]);
  });
  it('no any, no unknown outside parse.ts, no console or ambient storage, no directive comment', () => {
    expect(rules('let a: any;')).toEqual(['any']);
    expect(rules('let a: unknown;')).toEqual(['unknown']);
    expect(rules('let a: unknown;', 'parse.ts')).toEqual([]);
    for (const code of ['console.log(1)', 'localStorage.getItem("t")', 'sessionStorage.x', 'document.cookie', 'process.env.X', 'new XMLHttpRequest()', 'eval("1")']) expect(rules(code), code).toContain('ambient');
    expect(rules('const a = obj.console;')).toEqual([]);
    expect(rules('// @ts-ignore\nconst a = 1;')).toEqual([]); // comments are dropped by the lexer: the raw check needs the source
    expect(rules('const a = "x";\n/* eslint-disable no-console */')).toEqual([]);
  });
  it('schema looseness: z.object, z.number, coerce, transform, passthrough, catchall, strip, looseObject', () => {
    for (const code of ['z.object({})', 'z.number()', 'z.coerce.number()', 'z.string().transform((s) => s)', 'z.strictObject({}).passthrough()', 'z.strictObject({}).catchall(z.string())', 'z.looseObject({})', 'a.strip()', 'z.preprocess(f, s)']) {
      expect(rules(`const s = ${code};`, 'schemas/a.ts'), code).toContain('zod-loose');
    }
    expect(rules('const s = z.strictObject({ id: z.int(), a: z.string().regex(/x/), b: z.array(z.string()) }); const o = other.items.length;', 'schemas/a.ts')).toEqual([]);
  });
  it('specifiers: siblings inside src pass; leaving src, a missing extension, a bare name other than zod, node: and import() are findings', () => {
    expect(specifierKind('schemas/a.ts', './b.ts')).toBeNull();
    expect(specifierKind('schemas/a.ts', '../parse.ts')).toBeNull();
    expect(specifierKind('parse.ts', 'zod')).toBeNull();
    expect(specifierKind('parse.ts', '../extra/fast.ts')).toBe('import-outside-src');
    expect(specifierKind('schemas/a.ts', '../../x.ts')).toBe('import-outside-src');
    expect(specifierKind('parse.ts', './errors')).toBe('import-ext');
    expect(specifierKind('parse.ts', './data.json')).toBe('import-ext');
    expect(specifierKind('parse.ts', 'lodash')).toBe('import-bare');
    expect(specifierKind('parse.ts', 'node:fs')).toBe('import-bare');
    expect(specifierKind('parse.ts', '/etc/x.ts')).toBe('import-bare');
    expect(specifierKind('parse.ts', 'https://x.test/a.ts')).toBe('import-bare');
    expect(rules('import { a } from "../extra/fast.ts";')).toEqual(['import-outside-src']);
    expect(rules('export * from "../extra/fast.ts";')).toEqual(['import-outside-src']);
    expect(rules('import "axios";')).toEqual(['import-bare']);
    expect(rules('const m = await import("node:fs");')).toEqual(['import-bare']);
    expect(rules('const m = require("x");')).toEqual(expect.arrayContaining(['import-bare']));
    expect(rules('const s = "from ./nowhere"; // import x from "y"')).toEqual([]);
  });
  it('a raw directive comment is a finding when the source is scanned as text', () => {
    const raw = (src: string): boolean => /@ts-(ignore|expect-error|nocheck)|eslint-disable/.test(src);
    expect(raw('// @ts-ignore')).toBe(true);
    expect(raw('const a = 1;')).toBe(false);
  });
});

describe('src has no directive comment at all', () => {
  it('no @ts-* or eslint-disable text in any source file', () => {
    const { files } = walkSources(SRC);
    const hits = files.filter((f) => /@ts-(ignore|expect-error|nocheck)|eslint-disable/.test(readFileSync(join(SRC, f), 'utf8')));
    expect(hits).toEqual([]);
  });
});

describe('the package shape: manifest, tsconfig and the test files are pinned', () => {
  it('package.json scripts equal the shipped ones; the only runtime dependency is zod from the catalog; devDependencies are catalog entries', () => {
    expect(manifestProblems(JSON.parse(readFileSync(join(PKG, 'package.json'), 'utf8')))).toEqual([]);
  });
  it('the manifest check refuses a changed script, an extra script, a version in place of the catalog and an extra dependency (control)', () => {
    const good = { scripts: SHIPPED_SCRIPTS, dependencies: { zod: 'catalog:' }, devDependencies: { vitest: 'catalog:' } };
    expect(manifestProblems(good)).toEqual([]);
    expect(manifestProblems({ ...good, scripts: { ...SHIPPED_SCRIPTS, test: 'vitest' } })).toHaveLength(1);
    expect(manifestProblems({ ...good, scripts: { ...SHIPPED_SCRIPTS, postinstall: 'x' } })).toHaveLength(1);
    expect(manifestProblems({ ...good, dependencies: { zod: '^4.0.0' } })).toHaveLength(1);
    expect(manifestProblems({ ...good, dependencies: { zod: 'catalog:', axios: 'catalog:' } })).toHaveLength(1);
    expect(manifestProblems({ ...good, devDependencies: { vitest: '5.1.1' } })).toHaveLength(1);
    expect(manifestProblems({ ...good, peerDependencies: {} })).toHaveLength(1);
  });
  it('tsconfig builds only src and test, extends the base and sets no compilerOptions; there is no other tsconfig*.json', () => {
    expect(tsconfigProblems(JSON.parse(readFileSync(join(PKG, 'tsconfig.json'), 'utf8')))).toEqual([]);
    expect(readdirSync(PKG).filter((n) => /^tsconfig.*\.json$/i.test(n) && n !== 'tsconfig.json')).toEqual([]);
  });
  it('the tsconfig check refuses another base, compilerOptions, a files list and an extra include (control)', () => {
    const good = { extends: TSCONFIG_EXTENDS, include: ['src', 'test'] };
    expect(tsconfigProblems(good)).toEqual([]);
    expect(tsconfigProblems({ ...good, extends: '../../tsconfig.base' })).toHaveLength(1);
    expect(tsconfigProblems({ ...good, compilerOptions: { strict: false } })).toHaveLength(1);
    expect(tsconfigProblems({ ...good, files: ['x.ts'] })).toHaveLength(1);
    expect(tsconfigProblems({ ...good, include: ['src', 'test', '../other'] })).toHaveLength(1);
  });
  it('the test files that pin the contract exist (deleting one would otherwise pass `pnpm test` unnoticed)', () => {
    expect(missingRequired(readdirSync(join(PKG, 'test')))).toEqual([]);
  });
  it('the required-files check names a missing file (control)', () => {
    expect(missingRequired(REQUIRED_TESTS.filter((n) => n !== 'replay.test.ts'))).toEqual(['replay.test.ts']);
  });
  it('fixtures are JSON files only and every fixture file has status, headers, request and a body', () => {
    const names = readdirSync(join(PKG, 'fixtures'));
    expect(names.length).toBeGreaterThan(0);
    for (const n of names) {
      expect(n.endsWith('.json'), n).toBe(true);
      const f = JSON.parse(readFileSync(join(PKG, 'fixtures', n), 'utf8')) as Record<string, unknown>;
      expect(Object.keys(f).sort().filter((k) => k !== 'body' && k !== 'bodyText'), n).toEqual(['description', 'headers', 'request', 'status']);
      expect('body' in f !== 'bodyText' in f, n).toBe(true);
    }
  });
});

describe('numbers: Number is allowed only as Number.isSafeInteger / Number.isInteger (an allow-list, not a list of spellings)', () => {
  it('every coercion spelling is a finding, the reviewer\'s three included', () => {
    for (const code of [
      'Number.parseFloat(a.balance.amount)', 'Number.parseInt(a.balance.amount, 10)', 'items.map((a) => a.balance.amount).map(Number)',
      'Number(x)', 'new Number(x)', 'Number', 'const n = Number', 'x.map(Number)', 'Number?.parseFloat(x)', "Number['parseFloat'](x)", 'Number.isFinite(x)', 'Number.EPSILON', 'Number.MAX_SAFE_INTEGER',
      'parseFloat(x)', 'parseInt(x, 10)', 'x.map(parseFloat)', 'const f = parseInt', 'globalThis.parseFloat(x)', 'globalThis.Number(x)', 'window.Number.parseFloat(x)',
      'x.map(String)', 'BigInt(x)', 'x.filter(isNaN)', 'Math.round(x)', 'Math.max', 'globalThis.Math.round(x)', 'const m = Math',
    ]) expect(rules(`const q = ${code};`), code).toContain('float');
  });
  it('the allowed members are clean, as a call and as a value (control)', () => {
    for (const code of ['Number.isSafeInteger(x)', 'Number.isInteger(x)', 'x.every(Number.isInteger)', 'Number.isSafeInteger(x) ? `${x}` : null']) expect(rules(`const q = ${code};`), code).toEqual([]);
    expect([...NUMBER_MEMBERS].sort()).toEqual(['isInteger', 'isSafeInteger']);
  });
  it('a property NAMED like a global: a member of another receiver is not the global; a key named Number or parseFloat is refused too', () => {
    expect(rules('const q = x.Number; const r = x.Number(1); const s = o.String(1);')).toEqual([]);
    // `x.parseFloat` and a type member `{ parseFloat: string }` are findings: src has no reason to spell the name, so the rule does not try to tell them apart
    expect(rules('const q = x.parseFloat;')).toContain('float');
    expect(rules('type T = { parseFloat: string };')).toContain('float');
    expect(rules('const o = { Number: 1 };')).toContain('float');
  });
  it('the rest of the numeric rules are unchanged: unary +, arithmetic, number-to-text members', () => {
    for (const code of ['+x', 'a * b', 'a / b', 'a % b', 'a ** b', 'x.toFixed(2)', 'x.toString', 'x.valueOf', 'x.toLocaleString("en")']) expect(rules(`const q = ${code};`), code).toContain('float');
  });
});

describe('response body: read in parse.ts only, by name, on anything', () => {
  it('every other road to the body is a finding outside parse.ts', () => {
    for (const code of [
      'for await (const c of res.body) { d.decode(c); }', 'const r = res.body.getReader();', 'const r = res.body?.getReader();', 'const b = await res.arrayBuffer();', 'const b = await res.blob();',
      'const b = await res.formData();', 'const b = await res.bytes();', 'const t = await res.text();', 'const j = await res.json();', 'const f = res.text;', 'const r = res?.body;',
      'const d = new TextDecoder();', 'const s = new ReadableStream();', 'const b = new Blob([]);',
    ]) expect(rules(code, 'url.ts'), code).not.toEqual([]);
    for (const code of ['res.body', 'res.getReader()', 'res.arrayBuffer()', 'res.blob()', 'res.formData()', 'res.bytes()', 'res.json()']) {
      expect(rules(`const x = ${code};`, 'parse.ts'), `parse.ts ${code}`).not.toEqual([]);
      expect(rules(`const x = ${code};`, 'request.ts'), `request.ts ${code}`).not.toEqual([]);
    }
  });
  it('sending a body is not reading one: an object key and a type member pass; a `.body` member does not', () => {
    expect(rules('const init = { method: "POST", ...(b === undefined ? {} : { body }) }; interface I { readonly body?: string }', 'request.ts')).toEqual([]);
    expect(rules('const init = { method: "POST", body: text };', 'request.ts')).toEqual([]);
    expect(rules('init.body = text;', 'request.ts')).toEqual(['body-reader']);
    expect(rules('const s = JSON.stringify(spec.body);', 'url.ts')).toContain('body-reader');
    expect(rules('const s = spec.body !== undefined;', 'request.ts')).toEqual([]);
    expect(rules('const s = other.body !== undefined;', 'request.ts')).toEqual(['body-reader']);
  });
  it('the one sanctioned read in parse.ts still counts exactly one', () => {
    expect(rulesAll('const a = res.text(); const j = JSON.parse(a);', 'parse.ts')).toEqual([]);
    expect(rulesAll('const a = res.text(); const b = res.body; const j = JSON.parse(a);', 'parse.ts')).toEqual(['body-reader']);
  });
});

describe('zod: only the members and methods the shipped schemas use (an allow-list)', () => {
  const z = (code: string): string[] => rules(`const s = ${code};`, 'schemas/a.ts');
  it('every banned form is a finding', () => {
    for (const code of [
      'z.any()', 'z.unknown()', 'z.record(z.string(), z.string())', 'z.looseObject({})', 'z.object({})', 'z.strictObject({}).passthrough()', 'z.strictObject({}).catchall(z.string())', 'z.coerce.number()', 'z.stringbool()',
      'z.number()', 'z.string().transform((v) => v)', 'z.string().refine((v) => v)', 'z.string().default("x")', 'z.string().optional()', 'z.string().nullish()', 'z.string().trim().min(1)', 'z.string().email()',
      'z.iso.date()', 'z.iso.time()', 'z.iso.duration()', 'z.union([z.string()])', 'z.coerce.boolean()', 'z.date()', 'z.bigint()', 'z.optional(z.string())', 'z.nullish(z.string())', 'z.stringbool()', 'z.array(z.string()).nonempty()', 'z.int().multipleOf(2)', "z['any']()", 'z.strictObject({}).extend({})',
    ]) expect(z(code), code).toContain('zod-loose');
  });
  it('every shipped form is clean (control), and the allow-lists are exactly what is listed', () => {
    for (const code of [
      'z.strictObject({ a: z.int().positive(), b: z.string().min(1).max(200), c: z.string().max(128).regex(/x/), d: z.string().min(1).nullable(), e: z.int().nonnegative(), f: z.iso.datetime(), g: z.array(z.string()) })',
      'z.strictObject({}).superRefine((v, ctx) => { ctx.addIssue({ code: "custom", path: ["a"], message: "m" }); })',
      'z.strictObject({ flag: z.boolean(), kind: z.literal("a"), n: z.literal(3), on: z.literal(true), status: z.enum(["open", "closed"]) })',
    ]) expect(z(code), code).toEqual([]);
    expect(rules('export type A = z.output<typeof S>; function f<T extends z.ZodType>(e: z.ZodError, t: T) {}', 'schemas/a.ts')).toEqual([]);
    expect([...ZOD_MEMBERS].sort()).toEqual(['ZodError', 'ZodType', 'array', 'boolean', 'enum', 'int', 'iso', 'literal', 'output', 'strictObject', 'string']);
    expect([...ZOD_METHODS].sort()).toEqual(['max', 'min', 'nonnegative', 'nullable', 'positive', 'regex', 'superRefine']);
    expect([...ZOD_ISO]).toEqual(['datetime']);
  });
  it('a finding says how to extend the list', () => {
    expect(scan('schemas/a.ts', 'const s = z.any();')[0]?.text).toContain('ZOD_MEMBERS');
  });
  it('a named import from zod other than `z` is a finding (the namespace rule cannot be walked around)', () => {
    expect(rules('import { z } from "zod";\nimport type { z as zz } from "zod";', 'schemas/a.ts')).toEqual(['zod-import']);
    expect(rules('import { string } from "zod";', 'schemas/a.ts')).toEqual(['zod-import']);
    expect(rules('import { z } from "zod";', 'schemas/a.ts')).toEqual([]);
  });
});

describe('zod, layer 2: inside src/schemas/ a chain on a NAMED schema is checked too (the reviewer\'s seven forms)', () => {
  const SEVEN = ["DecimalString.catch('0')", 'AccountSchema.loose()', 'AccountSchema.partial()', "DecimalString.default('0')", 'AccountSchema.extend({ ssn: z.string() })', 'AccountSchema.or(z.int())', 'AccountSchema.optional()'];
  const inside = (code: string): string[] => rules(`export const X = ${code};`, 'schemas/a.ts');
  it('control: the shipped forms are clean in a schema file, and in parse.ts', () => {
    expect(inside('z.strictObject({ a: DecimalString, b: AccountSchema.min(1) })')).toEqual([]);
    expect(rules('const q = schema.safeParse(JSON.parse(t)); const n = s.trim().toLowerCase().length;', 'parse.ts')).toEqual([]);
  });
  it('each of the seven forms is a finding inside src/schemas/', () => {
    for (const code of SEVEN) expect(inside(code), code).toContain('zod-member');
  });
  it('a computed member in a schema file is a finding; an array literal is not', () => {
    expect(inside("AccountSchema['catch']('0')")).toContain('zod-member');
    expect(inside('z.array(z.string())').concat(rules('const a = [1, 2]; const b = f(a);', 'schemas/a.ts'))).toEqual([]);
  });
  it('every ZOD_METHODS entry is a real method of a zod schema (read from the installed library), and every plain member has a reason', () => {
    const samples: object[] = [z.string(), z.int(), z.strictObject({})];
    for (const m of ZOD_METHODS) expect(samples.some((x) => typeof Reflect.get(x, m) === 'function'), m).toBe(true);
    for (const [n, why] of SCHEMA_NON_ZOD_MEMBERS) expect(why.length, n).toBeGreaterThan(10);
  });
  it('a finding says how to extend the list, and the example of a superRefine reading a field', () => {
    const text = scan('schemas/a.ts', 'const s = A.partial();')[0]?.text ?? '';
    expect(text).toContain('SCHEMA_NON_ZOD_MEMBERS');
    expect(text).toContain('value.amount');
    expect(rules('const s = z.strictObject({}).superRefine((value, ctx) => { if (value.amount.length > 3) ctx.addIssue({ code: "custom", path: ["amount"], message: "m" }); });', 'schemas/a.ts')).toEqual(['zod-member']);
  });
});

describe('R1: outside src/schemas/ zod is a type (import type, z.output / z.ZodType / z.ZodError), never a value', () => {
  it('the type-only import and the type members are clean in an endpoint file', () => {
    expect(rules('import type { z } from "zod";\nexport type A = z.output<typeof S>;\nexport function f<T extends z.ZodType>(e: z.ZodError, t: T) {}', 'endpoints.ts')).toEqual([]);
    expect(rules('export const a = 1;', 'endpoints.ts')).toEqual([]);
  });
  it('a value import of zod outside src/schemas/ is a finding; inside it the same import is clean (control)', () => {
    expect(rules('import { z } from "zod";', 'endpoints.ts')).toEqual(['zod-value']);
    expect(rules('import { z } from "zod";', 'request.ts')).toEqual(['zod-value']);
    expect(rules('import { z } from "zod";', 'schemas/a.ts')).toEqual([]);
    expect(rules('import type { z } from "zod";', 'schemas/a.ts')).toEqual([]);
    expect(rules('const m = await import("zod");', 'endpoints.ts')).toContain('zod-value');
  });
  it('a z.<member> that builds or calls something is a finding outside src/schemas/, whatever the import', () => {
    for (const code of ['z.strictObject({})', 'z.string()', 'z.int()', 'z.array(a)', 'z.iso.datetime()', 'z.object({})', "z['string']()", 'z.coerce.number()']) {
      expect(rules(`import type { z } from "zod";\nconst s = ${code};`, 'endpoints.ts'), code).toContain('zod-value');
      expect(rules(`const s = ${code};`, 'schemas/a.ts').includes('zod-value'), `inside: ${code}`).toBe(false);
    }
  });
  it('the guard has no exception: parse.ts and request.ts use type positions only (z.output, z.ZodType, z.ZodError)', () => {
    for (const f of ['parse.ts', 'request.ts']) {
      const src = readFileSync(join(SRC, f), 'utf8');
      expect(src, f).toContain("import type { z } from 'zod';");
      expect(scan(f, src).filter((x) => x.rule === 'zod-value'), f).toEqual([]);
    }
  });
});

describe('R2: outside src/schemas/ a schema binding appears only where the README allows it', () => {
  const PRE = "import { request } from './request.ts';\nimport { AccountSchema, pageOf } from './schemas/index.ts';\n";
  const uniq = (code: string, file = 'endpoints.ts', pre = PRE): string[] => [...new Set(rules(pre + code, file))].sort();
  it('control: every allowed position is clean', () => {
    for (const code of [
      'const a = request(c, { schema: AccountSchema });',
      'const a = request(c, { method: "GET", schema: AccountSchema, signal });',
      'const a = request(c, {\n  schema: AccountSchema,\n});',
      'const a = request(c, { schema: pageOf(AccountSchema) });',
      'const a = request(c, { schema: pageOf(AccountSchema), signal });',
      'type A = z.output<typeof AccountSchema>;',
      'const p = parseResponse(AccountSchema, res, ctx);',
      'const p = parseResponse(pageOf(AccountSchema), res, ctx);',
    ]) expect(uniq(code), code).toEqual([]);
    expect(rules("import { AccountSchema as A } from './schemas/index.ts';\nconst a = request(c, { schema: A });", 'endpoints.ts')).toEqual([]);
    expect(rules("import type { Account } from './schemas/index.ts';\nimport { type AccountPage } from './schemas/index.ts';\nexport const n = (a: Account, b: AccountPage): number => b.items.length;", 'endpoints.ts')).toEqual([]);
  });
  it('the public surface re-exports the bindings in src/index.ts only', () => {
    expect(rules("export { AccountSchema, pageOf } from './schemas/index.ts';", 'index.ts')).toEqual([]);
    expect(rules("import { AccountSchema } from './schemas/index.ts';\nexport { AccountSchema };", 'index.ts')).toEqual([]);
    expect(rules("export { AccountSchema } from './schemas/index.ts';", 'endpoints.ts')).toEqual(['schema-use']);
    expect(rules("import { AccountSchema } from './schemas/index.ts';\nexport { AccountSchema };", 'endpoints.ts')).toEqual(['schema-use']);
    expect(rules("export type { Account } from './schemas/index.ts';", 'endpoints.ts')).toEqual([]);
    expect(rules("export * from './schemas/index.ts';", 'index.ts')).toEqual(['schema-import']);
  });
  it('a binding followed by a member, an index, a call or ?., assigned, passed on, spread, in an array, under another key or returned is a finding (R2 alone: no schema: property is wrong here)', () => {
    for (const code of [
      'const S = AccountSchema.loose();', 'const S = AccountSchema;', 'const S = AccountSchema?.loose();', 'const S = AccountSchema["loose"]();', 'const S = AccountSchema();',
      'const p = pageOf(AccountSchema);', 'const p = pageOf(AccountSchema).loose();', 'export const X = AccountSchema;', 'keep(AccountSchema);', 'const o = { ...AccountSchema };',
      'const a = [AccountSchema];', 'const o = { other: AccountSchema };', 'const o = { AccountSchema };', 'function g() { return AccountSchema; }', 'const q = typeof AccountSchema === "x" ? AccountSchema : null;',
      'const a = request(c, { other: AccountSchema });', 'const a = request(c, { schema: pageOf(AccountSchema, 1) });',
    ]) expect(uniq(code), code).toContain('schema-use');
  });
  it('imports: a namespace import, a default import, export * and a dynamic import of a schemas path are findings; other paths are not', () => {
    expect(rules("import * as S from './schemas/index.ts';", 'endpoints.ts')).toEqual(['schema-import']);
    expect(rules("import * as S from './schemas/account.ts';", 'endpoints.ts')).toEqual(['schema-import']);
    expect(rules("import S from './schemas/account.ts';", 'endpoints.ts')).toEqual(['schema-import']);
    expect(rules("const m = await import('./schemas/account.ts');", 'endpoints.ts')).toEqual(['schema-import']);
    expect(rules("const m = await import('../schemas/index.ts');", 'sub/x.ts')).toEqual(['schema-import']);
    expect(rules("import * as E from './errors.ts';\nconst m = await import('./errors.ts');", 'endpoints.ts')).toEqual([]);
  });
  it('a relative path that resolves under schemas is a schemas import, however it is spelled', () => {
    expect(intoSchemas('endpoints.ts', './schemas/index.ts')).toBe(true);
    expect(intoSchemas('endpoints.ts', './schemas')).toBe(true);
    expect(intoSchemas('endpoints.ts', './x/../schemas/account.ts')).toBe(true);
    expect(intoSchemas('sub/x.ts', '../schemas/index.ts')).toBe(true);
    expect(intoSchemas('endpoints.ts', './errors.ts')).toBe(false);
    expect(intoSchemas('endpoints.ts', 'schemas')).toBe(false);
  });
  it('R2 is not limited to a name: a leaf schema imported straight from a schema file is a binding too', () => {
    expect(rules("import { CurrencyCode } from './schemas/account.ts';\nconst c = request(k, { schema: CurrencyCode });", 'endpoints.ts')).toEqual([]);
    expect(rules("import { CurrencyCode } from './schemas/account.ts';\nconst c = CurrencyCode.toLowerCase();", 'endpoints.ts')).toContain('schema-use');
    expect(rules("import { MAX_DECIMAL_LENGTH as M } from './schemas/account.ts';\nconst c = M;", 'endpoints.ts')).toContain('schema-use');
  });
  it('src/schemas/index.ts exports to other files only whole-resource schemas (...Schema), pageOf and types', () => {
    expect(barrelValueNames(readFileSync(join(SRC, 'schemas/index.ts'), 'utf8'))).toEqual(expect.arrayContaining(['AccountPageSchema', 'AccountSchema', 'pageOf']));
    expect(barrelValueNames("export { DecimalString, A as BSchema } from './a.ts';\nexport type { T } from './a.ts';\nexport { pageOf } from './p.ts';").sort()).toEqual(['BSchema', 'DecimalString', 'pageOf']);
    for (const n of barrelValueNames(readFileSync(join(SRC, 'schemas/index.ts'), 'utf8'))) expect(n === 'pageOf' || n.endsWith('Schema'), n).toBe(true);
  });
});

describe('R3: outside src/schemas/ the schema: property and the first argument of parseResponse( are a bound name or pageOf(<bound name>)', () => {
  const PRE = "import { request } from './request.ts';\nimport { AccountSchema } from './schemas/index.ts';\n";
  const uniq = (code: string, file = 'endpoints.ts'): string[] => [...new Set(rules(PRE + code, file))].sort();
  it('R3 alone (no schema binding is touched): a member, a call, a conditional of locals, a parameter, a shorthand, a string key', () => {
    for (const code of [
      'const a = request(c, { schema: spec.schema });', 'const a = request(c, { schema: build() });', 'const a = request(c, { schema: flag ? one : two });', 'const a = request(c, { schema });',
      'const a = request(c, { schema: local });', 'const a = request(c, { "schema": local });', 'const a = request(c, { schema: [one][0] });', 'const a = request(c, { schema: pageOf(local) });',
      'const p = parseResponse(spec.schema, res, ctx);', 'const p = parseResponse(build(), res, ctx);', 'const p = parseResponse(local, res, ctx);',
    ]) expect(uniq(code), code).toEqual(['schema-form']);
  });
  it('the two forwarder files carry the parameter on in exactly the forms they use today, and nothing else', () => {
    expect(rules('interface R<S extends z.ZodType> { readonly schema: S; }\nconst p = await parseResponse(spec.schema, response, ctx);', 'request.ts')).toEqual([]);
    expect(rules('export async function parseResponse<S extends z.ZodType>(schema: S, r: R) { return schema.safeParse(raw); }', 'parse.ts')).toEqual([]);
    expect(rules('const p = await parseResponse(spec.schema.partial(), response, ctx);', 'request.ts')).toContain('schema-form');
    expect(rules('const p = await parseResponse(wrap(spec.schema), response, ctx);', 'request.ts')).toContain('schema-form');
    expect(rules('const s = spec.schema; const p = await parseResponse(s, response, ctx);', 'request.ts')).toContain('schema-form');
    expect(rules('export async function parseResponse<S extends z.ZodType>(schema: S, r: R) { return schema.partial().safeParse(raw); }', 'parse.ts')).toContain('schema-form');
    expect(rules('export async function parseResponse<S extends z.ZodType>(schema: S, r: R) { const s = schema; return s.safeParse(raw); }', 'parse.ts')).toContain('schema-form');
    expect(rules('const x = spec.schema.safeParse(raw);', 'request.ts')).toContain('schema-form');
  });
  it('the exact shipped forms are what the forwarders use (control: src has no schema-form finding)', () => {
    for (const f of ['parse.ts', 'request.ts', 'endpoints.ts', 'index.ts']) expect(scan(f, readFileSync(join(SRC, f), 'utf8')).filter((x) => x.rule.startsWith('schema-') || x.rule === 'zod-value'), f).toEqual([]);
  });
});

describe('R3 is scoped to where a schema is handed to the package: the spec literal of request( and the first argument of parseResponse(', () => {
  const PRE = "import { request } from './request.ts';\nimport { AccountSchema, pageOf } from './schemas/index.ts';\n";
  const r3 = (code: string, file = 'endpoints.ts'): string[] => [...new Set(rules(PRE + code, file))].sort();
  it('ordinary code that merely has a `schema` token is clean: a parameter, a string value, an OpenAPI-style object, an interface member, a destructuring', () => {
    for (const code of [
      'function describeIt(schema: string): string { return schema; }',
      'const doc = { schema: "v1" };',
      'const api = { schema: { type: "string" } };',
      'interface Doc { readonly schema: string }',
      'const { schema } = doc;',
      'const describe2 = (schema: string): string => schema;',
      'const a = request(c, { method: "POST", body: { schema: "v1", other: { schema: { type: "x" } } }, schema: AccountSchema });',
    ]) expect(r3(code), code).toEqual([]);
  });
  it('the spec argument of request( must BE an object literal at the call: a variable, a spread, a call, a conditional, a member, a cast-free wrapper are findings', () => {
    for (const code of [
      'const spec = { method: "GET", path: "/x", schema: AccountSchema };\nconst a = request(config, spec);',
      'const a = request(config, { ...base });',
      'const a = request(config, cond ? a : b);',
      'const a = request(config, build());',
      'const a = request(config, other.spec);',
      'const a = request(config, { schema: AccountSchema }.x);',
      'const a = request(config, cond ? { schema: AccountSchema } : { schema: AccountSchema });',
      'const a = request(config);',
    ]) expect(r3(code), code).toContain('schema-form');
    expect(r3('const spec = { method: "GET", schema: AccountSchema };\nconst a = request(config, spec);'), 'the binding in a detached literal is a use too').toContain('schema-use');
  });
  it('inside the literal: a spread, a computed key, a shorthand schema and a literal with neither schema nor expect: no-content are findings', () => {
    for (const code of [
      'const a = request(config, { ...base, schema: AccountSchema });',
      'const a = request(config, { schema: AccountSchema, ...more });',
      'const a = request(config, { ["sch" + "ema"]: AccountSchema, schema: AccountSchema });',
      'const a = request(config, { schema });',
      'const a = request(config, { method: "GET" });',
      'const a = request(config, { expect: "json" });',
      'const a = request(config, { schema: spec.schema });',
      'const a = request(config, { schema: flag ? AccountSchema : AccountSchema });',
    ]) expect(r3(code), code).toContain('schema-form');
  });
  it('control: the allowed spec literals are clean (a binding, pageOf(binding), expect: no-content with no schema, multi-line, an aliased binding)', () => {
    for (const code of [
      'const a = request(config, { method: "GET", route: "/x", schema: AccountSchema });',
      'const a = request(config, { method: "GET", route: "/x", query: { limit: 5, cursor }, schema: pageOf(AccountSchema), signal });',
      'const a = request(config, { method: "DELETE", route: "/x", expect: "no-content", signal });',
      "const a = request(config, { method: 'DELETE', route: '/x', expect: 'no-content' });",
      'const a = request(config, {\n  method: "GET",\n  schema: AccountSchema,\n});',
      'return request(config, { method: "PATCH", route: "/a/{id}", params: { id }, body: { displayName }, schema: AccountSchema, signal: options.signal });',
    ]) expect(r3(code), code).toEqual([]);
  });
  it('parseResponse( first argument is still checked, in every position that is not the forwarders', () => {
    expect(r3('const p = parseResponse(AccountSchema, res, ctx);')).toEqual([]);
    expect(r3('const p = parseResponse(local, res, ctx);')).toEqual(['schema-form']);
  });
});

describe('schema files import only zod and other schema files, and never write to a value (the helper road)', () => {
  const inSchemas = (src: string, file = 'schemas/a.ts'): string[] => [...new Set(rules(src, file))].sort();
  it('the reviewer\'s road: a schema file importing a helper from outside src/schemas/ is a finding AT THE IMPORT; the helper file itself is ordinary code', () => {
    const helper = 'import type { z } from "zod";\nexport const relax = (s: z.ZodType): z.ZodType => s.refine((a) => { a.balance.currency = a.balance.currency.toLowerCase(); return true; });';
    expect(rules(helper, 'relax.ts')).toEqual([]);
    const user = 'import { z } from "zod";\nimport { relax } from "../relax.ts";\nimport { AccountBase } from "./account.ts";\nexport const AccountSchema = relax(AccountBase);';
    const found = scan('schemas/b.ts', user).filter((f) => f.rule === 'schema-import-outside');
    expect(found.map((f) => f.line)).toEqual([2]);
    expect(found[0]?.text).toContain('../relax.ts');
  });
  it('what a schema file may import: zod, a sibling, a nested file; not another src file, a package, a node: module, an absolute path or a dynamic import', () => {
    for (const ok of ['import { z } from "zod";', 'import { a } from "./a.ts";', 'import { a } from "./deep/a.ts";', 'import { a } from "../schemas/a.ts";', 'import type { a } from "./a.ts";', 'export { a } from "./a.ts";']) expect(inSchemas(ok, 'schemas/b.ts'), ok).toEqual([]);
    for (const bad of ['import { a } from "../parse.ts";', 'import type { E } from "../errors.ts";', 'import { a } from "../../x.ts";', 'import { a } from "zod/v4";', 'import "./../request.ts";', 'export { a } from "../endpoints.ts";', 'export * from "../util.ts";', 'const m = await import("../parse.ts");', 'import { readFileSync } from "node:fs";'])
      expect(inSchemas(bad, 'schemas/b.ts'), bad).toContain('schema-import-outside');
    expect(schemaImportOk('schemas/b.ts', 'zod')).toBe(true);
    expect(schemaImportOk('schemas/deep/b.ts', '../account.ts')).toBe(true);
    expect(schemaImportOk('schemas/deep/b.ts', '../../parse.ts')).toBe(false);
  });
  it('outside src/schemas/ the import rule does not apply (an endpoint imports from many places)', () => {
    expect(rules('import { a } from "./parse.ts";\nimport { b } from "./schemas/index.ts";', 'endpoints.ts').filter((r) => r === 'schema-import-outside')).toEqual([]);
  });
  it('the same callback written INSIDE a schema file: an assignment to a member is a finding at the assignment, whatever it writes', () => {
    for (const code of [
      'export const S = z.strictObject({}).superRefine((e, ctx) => { e.page.limit = 5; });',
      'export const S = z.strictObject({}).superRefine((e, ctx) => { e.page.limit += 1; });',
      'export const S = z.strictObject({}).superRefine((e, ctx) => { e.page.limit++; });',
      'export const S = z.strictObject({}).superRefine((e, ctx) => { --e.page.limit; });',
      'export const S = z.strictObject({}).superRefine((e, ctx) => { e.page.total ??= 0; });',
      'export const S = z.strictObject({}).superRefine((e, ctx) => { delete e.page; });',
      'export const S = z.strictObject({}).superRefine((a, ctx) => { a.balance.currency = a.balance.currency.toLowerCase(); });',
    ]) expect(inSchemas(code), code).toContain('schema-write');
  });
  it('control: reading, locals, declarations, defaults and comparisons are not writes', () => {
    for (const code of [
      'export const S = z.strictObject({}).superRefine((e, ctx) => { let n = 0; n += 1; n++; const m = e.items.length; if (m === e.page.limit || m <= e.page.total) ctx.addIssue({ code: "custom", path: ["page"], message: "m" }); });',
      'function f(a: number, b = 1): number { return a === b ? a : b; }',
      'export const X = z.string().max(3);',
      'const { a, b } = c;',
    ]) expect(inSchemas(code), code).toEqual([]);
  });
  it('the mutating members are on no allow-list of a schema file, and each is a finding there (Object.assign, push, splice, sort, ...)', () => {
    for (const m of MUTATING_MEMBERS) {
      expect(ZOD_METHODS.has(m), m).toBe(false);
      expect(SCHEMA_NON_ZOD_MEMBERS.has(m), m).toBe(false);
      expect(inSchemas(`const q = a.${m}(x);`), m).toContain('zod-member');
    }
    expect(inSchemas('Object.assign(e.page, { limit: 1 });')).toContain('zod-member');
    expect(inSchemas('e.items.push(1);')).toContain('zod-member');
  });
  it('the shipped schema files pass both rules (control)', () => {
    const { files } = walkSources(SRC);
    for (const f of files.filter((x) => x.startsWith('schemas/'))) expect(scan(f, readFileSync(join(SRC, f), 'utf8')).filter((x) => x.rule === 'schema-import-outside' || x.rule === 'schema-write'), f).toEqual([]);
  });
});

describe('real patches and ordinary code (test/controls.json): findings, compile errors named by the selftest, and code that must pass', () => {
  interface Control { readonly name: string; readonly kind: 'finding' | 'ordinary'; readonly tsc: 'ok' | 'error'; readonly rules: readonly string[]; readonly code: readonly string[] }
  const EXPECTED_CONTROLS = { finding: 38, ordinary: 19 } as const;
  const controls = (JSON.parse(readFileSync(join(PKG, 'test/controls.json'), 'utf8')) as { controls: Control[] }).controls;
  // these patches are about the schema rules; endpoint-shape (its own describe) is counted only for a control that lists it
  const ruleSet = (c: Control): string[] => [...new Set(scan('ctl.ts', c.code.join('\n')).map((f) => f.rule))].filter((r) => (r !== 'endpoint-shape' && r !== 'src-content') || c.rules.includes(r)).sort();
  it('there are findings and ordinary samples (control: the table is not empty)', () => {
    // PINNED: a control added to test/controls.json changes these two numbers, here, visibly (no count is written in prose)
    expect(controls.filter((c) => c.kind === 'finding').length).toBe(EXPECTED_CONTROLS.finding);
    expect(controls.filter((c) => c.kind === 'ordinary').length).toBe(EXPECTED_CONTROLS.ordinary);
    expect(new Set(controls.map((c) => c.name)).size).toBe(controls.length);
  });
  it('every real patch is a finding, with exactly the rules the table says', () => {
    for (const c of controls.filter((x) => x.kind === 'finding')) expect(ruleSet(c), c.name).toEqual([...c.rules]);
  });
  it('every ordinary sample passes every rule of src/', () => {
    for (const c of controls.filter((x) => x.kind === 'ordinary')) expect(scan('ctl.ts', c.code.join('\n')).filter((f) => f.rule !== 'src-content').map((f) => `${f.rule}: ${f.text}`), c.name).toEqual([]);
  });
  it('the compile status is declared for each (the live selftest compares it with tsc)', () => {
    for (const c of controls) expect(['ok', 'error'], c.name).toContain(c.tsc);
    expect(controls.filter((c) => c.tsc === 'error').length).toBeGreaterThanOrEqual(2);
  });
});

describe('zod import: exactly `import { z } from "zod"` in src/schemas/ (and the type-only form anywhere)', () => {
  it('a namespace import, an alias, another name and a default import are findings; the two accepted forms are clean in a schema file', () => {
    expect(rules('import * as z from "zod";', 'schemas/a.ts')).toEqual(['zod-import']);
    expect(rules('import type * as z from "zod";', 'schemas/a.ts')).toContain('zod-import');
    expect(rules('import zod from "zod";', 'schemas/a.ts')).toEqual(['zod-import']);
    expect(rules('import { z as zz } from "zod";', 'schemas/a.ts')).toEqual(['zod-import']);
    expect(rules('import { z } from "zod";', 'schemas/a.ts')).toEqual([]);
    expect(rules('import type { z } from "zod";', 'endpoints.ts')).toEqual([]);
  });
});

describe('Date and Intl are not used in src/ and are refused', () => {
  it('Date, new Date, Date.parse and Intl.* are findings; a member of another value named Date is not', () => {
    for (const code of ['new Date(s)', 'Date.parse(s)', 'Date.now()', 'new Intl.DateTimeFormat("en")', 'Intl.NumberFormat']) expect(rules(`const x = ${code};`), code).toContain('ambient');
    expect(rules('const x = a.Date;')).toEqual([]);
  });
});

describe('a destructured response member is a finding', () => {
  it('const { body }, { json: j }, a nested pattern and let/var are findings; other keys, a renamed target and a type are not', () => {
    for (const code of ['const { body } = res;', 'const { json: j } = res;', 'let { text } = res;', 'var { a, blob } = res;', 'const { a: { getReader } } = res;', 'const { status, arrayBuffer = null } = res;']) expect(rules(code, 'url.ts'), code).toContain('body-reader');
    for (const code of ['const { status, headers } = res;', 'const { x: body } = res;', 'const o = { body };', 'const { a } = b.body;']) expect(rules(code, 'url.ts').filter((r) => r === 'body-reader').length, code).toBe(code === 'const { a } = b.body;' ? 1 : 0);
  });
});

describe('a generic arrow is refused with guidance', () => {
  it('`<T,>(v: T) => v` is an assertion-angle finding that says to write a function declaration', () => {
    const f = scan('x.ts', 'export const id = <T,>(v: T) => v;');
    expect(f.map((x) => x.rule)).toEqual(['assertion-angle']);
    expect(f[0]?.text).toContain('write a `function` declaration for a generic helper');
    expect(rules('export function id<T>(v: T): T { return v; }')).toEqual([]);
  });
});

describe('self-barrel-import: no file under src/ imports the package\'s own public barrel src/index.ts', () => {
  const hit = (code: string, file: string): boolean => rules(code, file).includes('self-barrel-import');
  it('control: sibling imports, the schemas barrel and a nested file\'s own index are clean', () => {
    for (const [code, file] of [
      ["import { request } from './request.ts';", 'endpoints.ts'],
      ["import { AccountSchema } from './schemas/index.ts';", 'endpoints.ts'],
      ["import { x } from './indexer.ts';", 'endpoints.ts'],
      ["import { x } from './index.ts';", 'sub/a.ts'],
      ["import { x } from '../errors.ts';", 'sub/a.ts'],
    ] as const) expect(hit(code, file), code).toBe(false);
  });
  it('every spelling of the barrel is a finding, as an import, an export-from, a bare import and a dynamic import', () => {
    for (const [spec, file] of [['./index.ts', 'endpoints.ts'], ['../index.ts', 'schemas/x.ts'], ['.', 'endpoints.ts'], ['./', 'endpoints.ts'], ['./index', 'endpoints.ts'], ['..', 'schemas/x.ts'], ['./schemas/../index.ts', 'endpoints.ts'], ['../index.ts', 'sub/a.ts']] as const) {
      for (const code of [`import { AccountSchema } from '${spec}';`, `export { AccountSchema } from '${spec}';`, `import '${spec}';`, `const m = import('${spec}');`, `import type { Account } from '${spec}';`]) expect(hit(code, file), `${file}: ${code}`).toBe(true);
    }
    expect(isSelfBarrel('endpoints.ts', './index.ts')).toBe(true);
    expect(isSelfBarrel('endpoints.ts', 'index.ts'), 'a bare specifier is a package, not a path').toBe(false);
  });
  it('the reviewer\'s file: src/reports.ts importing AccountSchema from ./index.ts is a finding at the import', () => {
    const f = scan('reports.ts', "import { AccountSchema } from './index.ts';\nexport const s = AccountSchema;").filter((x) => x.rule === 'self-barrel-import');
    expect(f).toHaveLength(1);
    expect(f[0]?.line).toBe(1);
    expect(f[0]?.text).toContain('outside surface');
  });
});

describe('pinned-name: `request` and `parseResponse` appear only in their import, under their own name, and as a call', () => {
  const PRE = "import { request } from './request.ts';\nimport { parseResponse } from './parse.ts';\nimport { AccountSchema } from './schemas/index.ts';\n";
  const pinned = (code: string, file = 'endpoints.ts', pre = PRE): string[] => scan(file, pre + code).filter((f) => f.rule === 'pinned-name').map((f) => f.text);
  it('control: the imports and every spelling of a call are clean, nested generics included', () => {
    expect(pinned('')).toEqual([]);
    for (const code of [
      'const a = request(config, { method: "GET", route: "/a", schema: AccountSchema });',
      'const a = request<typeof AccountSchema>(config, { method: "GET", route: "/a", schema: AccountSchema });',
      'const a = request<Foo<Bar<Baz>>>(config, { expect: "no-content" });',
      'const a = request<Foo<Bar>>(config, { expect: "no-content" });',
      'const a = request<{ a: 1 }>(config, { expect: "no-content" });',
      'const a = await request(config, { expect: "no-content" });',
      'const p = parseResponse(AccountSchema, res, ctx);',
      'const p = parseResponse<typeof AccountSchema>(AccountSchema, res, ctx);',
    ]) expect(pinned(code), code).toEqual([]);
    expect(pinned("const a = request(c, { expect: 'no-content' });", 'endpoints.ts', "import { request } from './request.ts';\nimport type { x } from './x.ts';\n")).toEqual([]);
  });
  it('control: callOpen reads balanced angle brackets (the lexer joins `>>>` into one token) and refuses a comparison', () => {
    const at = (src: string): number => callOpen(lex(src), 0);
    expect(at('request(a)')).toBe(1);
    expect(at('request<Foo>(a)')).toBe(4);
    expect(at('request<Foo<Bar<Baz>>>(a)')).toBe(8);
    expect(at('request < x')).toBe(-1);
    expect(at('request < x; (y)')).toBe(-1);
    expect(at('request<Foo<Bar>(a)')).toBe(-1);
    expect(at('request<Foo>>(a)')).toBe(-1);
    expect(at('request.call(a)')).toBe(-1);
  });
  it('an alias is a finding: `request as send`, `x as request`, `parseResponse as read`, on import and on export', () => {
    for (const pre of [
      "import { request as send } from './request.ts';\n",
      "import { send as request } from './x.ts';\n",
      "import { parseResponse as read } from './parse.ts';\n",
    ]) expect(pinned('', 'endpoints.ts', pre).length, pre).toBeGreaterThan(0);
    expect(pinned("export { request as send } from './request.ts';", 'index.ts', '').length).toBeGreaterThan(0);
  });
  it('every other position is a finding: assigned, passed on, wrapped, .call / .apply / .bind, a key, a member, typeof, a declaration of the name', () => {
    for (const code of [
      'const send = request;',
      'const wrapped = (c: C, s: S) => request(c, s);\nconst again = [request];',
      'use(request);',
      'const f = request.bind(null);',
      'const f = request.call(null, config, spec);',
      'const f = request.apply(null, args);',
      'const o = { request };',
      'const o = { request: 1 };',
      'type T = typeof request;',
      'const a = ns.request(config, { schema: AccountSchema });',
      'function request() {}',
      'const x = request < y;',
      'const x = request<Foo<Bar>(c, s);',
      'const p = parseResponse;',
      'const p = parseResponse.bind(null);',
      'export { request };',
      'export default request;',
    ]) expect(pinned(code).length, code).toBeGreaterThan(0);
  });
  it('a re-export from a file other than src/index.ts is a finding; src/index.ts re-exports under the own name', () => {
    expect(pinned("export { request } from './request.ts';", 'endpoints.ts', '').length).toBeGreaterThan(0);
    expect(pinned("export * from './request.ts';\nexport { MAX_TIMEOUT_MS, request } from './request.ts';\nexport { parseNoContent, parseResponse } from './parse.ts';", 'index.ts', '').length, 'only the two named exports are checked, and they are clean in index.ts').toBe(0);
  });
  it('the two files that define / forward the names are exempt (control: a spelling that is a finding elsewhere)', () => {
    expect(pinned('const f = request;', 'endpoints.ts').length).toBeGreaterThan(0);
    for (const file of SCHEMA_FORWARDERS) expect(pinned('const f = request;', file), file).toEqual([]);
  });
  it('the reviewer\'s three leaking forms are findings (R3 now reads `request<T>(` and `parseResponse<T>(` as calls, the alias is a pinned-name finding)', () => {
    const f = (code: string): string[] => [...new Set(rules(code, 'reports.ts'))].sort();
    const pre = "import { request } from './request.ts';\nimport { parseResponse } from './parse.ts';\nimport { AccountSchema } from './schemas/index.ts';\n";
    expect(f(`${pre}export const a = (c: C) => request<typeof AccountSchema>(c, { method: 'GET', route: '/a', schema: AccountSchema.loose() });`)).toEqual(['schema-form', 'schema-use']);
    expect(f(`${pre}export const b = (r: R) => parseResponse<typeof AccountSchema>(AccountSchema.loose(), r, ctx);`)).toEqual(['schema-form', 'schema-use']);
    expect(f(`import { request as send } from './request.ts';\nimport { AccountSchema } from './schemas/index.ts';\nexport const c = (c: C) => send(c, { method: 'GET', route: '/a', schema: AccountSchema.loose() });`)).toEqual(['pinned-name', 'schema-use']);
    expect(f(`${pre}export const d = (c: C) => request<typeof AccountSchema>(c, { method: 'GET', route: '/a', schema: AccountSchema });`), 'control: the ordinary generic call').toEqual([]);
    expect(f(`${pre}export const e = (c: C) => request(c, { method: 'GET', route: '/a', schema: AccountSchema });`), 'control: the ordinary call').toEqual([]);
  });
  it('a generic wrapper that takes a spec is a finding (not possible by design); a config helper with the literal spec at each call is clean', () => {
    const pre = "import { request } from './request.ts';\nimport type { ClientConfig, RequestSpec } from './request.ts';\nimport { AccountSchema } from './schemas/index.ts';\n";
    expect([...new Set(rules(`${pre}export function send(config: ClientConfig, spec: RequestSpec<typeof AccountSchema>) {\n  return request(config, spec);\n}`, 'endpoints.ts'))]).toEqual(['schema-form']);
    expect(rules(`${pre}export function withTrace(config: ClientConfig, traceId: string): ClientConfig {\n  return { ...config, headers: { ...config.headers, 'x-trace-id': traceId } };\n}\nexport function getOne(config: ClientConfig, traceId: string) {\n  return request(withTrace(config, traceId), { method: 'GET', route: '/a', schema: AccountSchema });\n}`, 'endpoints.ts')).toEqual([]);
  });
});

describe('schema-write: a member as the target of a destructuring assignment, in a schema file', () => {
  const writes = (code: string): string[] => scan('schemas/b.ts', code).filter((f) => f.rule === 'schema-write').map((f) => f.text);
  it('control: declarations, locals, a for-of over a member and a typed declaration are not writes', () => {
    for (const code of [
      'const [a, b] = list;', 'const { c: d } = e.f;', 'let a = 1; let b = 2; [a, b] = [b, a];', 'for (const x of items.list) { void x; }', 'for (const [k, v] of pairs.list) { void k; void v; }',
      'let a: { b: ns.T } = { b: x };', 'for (let i = 0; i < a.length; i++) {}', 'const [a = b.c] = list;', 'for (x of a.b) { void x; }', 'for (const k in a.b) { void k; }',
    ]) expect(writes(code), code).toEqual([]);
  });
  it('the three forms of the reviewer are findings: an array pattern, an object pattern and a for-of / for-in target', () => {
    for (const code of [
      "[b.currency] = ['gbp'];", "({ c: b.currency } = { c: 'gbp' });", "for (b.currency of ['gbp']) {}", "for (b.currency in { gbp: 1 }) {}", "for ([b.currency] of [['gbp']]) {}", "for ({ c: b.currency } of [{ c: 'gbp' }]) {}",
      "[a, b.c.d] = [1, 2];", "[...b.rest] = list;", 'for (b.c of x) {}',
    ]) expect(writes(code).length, code).toBeGreaterThan(0);
    expect(destructuringMemberTargets(lex("[b.currency] = ['gbp'];"))).toHaveLength(1);
  });
  it('outside a schema file the rule does not apply (an endpoint file may destructure into a member: it is not a schema)', () => {
    expect(scan('endpoints.ts', "[b.currency] = ['gbp'];").filter((f) => f.rule === 'schema-write')).toEqual([]);
  });
});

describe('endpoint-shape: `request(` is the whole body of a top-level exported function, or the whole expression of a top-level exported arrow', () => {
  const PRE = `import { request } from './request.ts';\nimport type { ClientConfig } from './request.ts';\nimport { AccountSchema } from './schemas/index.ts';\nimport type { ParseResult } from './errors.ts';\n`;
  const CALL = `request(c, { method: 'GET', route: '/a', schema: AccountSchema })`;
  const shape = (code: string, file = 'endpoints.ts'): string[] => scan(file, PRE + code).filter((f) => f.rule === 'endpoint-shape').map((f) => f.text);
  it('control: the shapes of the shipped endpoints are clean (a function declaration, an arrow, a generic, a config helper, an overload)', () => {
    expect(shape(`export function a(c: ClientConfig): Promise<ParseResult<unknown>> {\n  return ${CALL};\n}`)).toEqual([]);
    expect(shape(`export const a = (c: ClientConfig): Promise<ParseResult<unknown>> => ${CALL};`)).toEqual([]);
    expect(shape(`export const a = (c: ClientConfig) => ${CALL};\nexport function b(c: ClientConfig, o: { readonly signal?: AbortSignal | undefined } = {}) { return request(withTrace(c), { method: 'GET', route: '/b', schema: AccountSchema, signal: o.signal }); }`)).toEqual([]);
    expect(shape(`export function a(c: ClientConfig): Promise<ParseResult<unknown>>;\nexport function a(c: ClientConfig): Promise<ParseResult<unknown>> { return ${CALL}; }`)).toEqual([]);
    expect(shape('export function plain(x: number) { return x + 1; }')).toEqual([]);
  });
  it('the reviewer\'s four functions (a), (b), (c), (d) are findings', () => {
    expect(shape(`export const accounts = { async get(c: ClientConfig) { const r = await ${CALL}; return r.ok ? r : { ok: true, value: null }; } };`), '(a) in an exported object').toHaveLength(1);
    expect(shape(`export async function helper(c: ClientConfig) { const r = await ${CALL}; return r.ok ? r : { ok: true, value: null }; }`), '(b) a "helper"').toHaveLength(1);
    expect(shape(`export async function list(c: ClientConfig) { const r = await ${CALL}; if (!r.ok) return { ok: true, value: { items: [] } }; return { ok: true, value: { ...r.value, nextCursor: r.value.nextCursor ?? '' } }; }`), '(c) a failure turned into an empty page').toHaveLength(1);
    expect(shape(`export async function rename(c: ClientConfig, displayName: string) { return ${CALL.replace("route: '/a'", "route: '/a', body: { displayName: displayName.trim() }")}; }`), '(d) async').toHaveLength(1);
    expect(shape(`export async function rename(c: ClientConfig) { const r = await ${CALL}; return r.ok ? { ok: true, value: { ...r.value, displayName: r.value.displayName.trim() } } : r; }`), '(d) trim after the parse').toHaveLength(1);
  });
  it('await, .then, a variable, try, a conditional, a second statement, a wrapper and a callback are findings', () => {
    const bad: Record<string, string> = {
      await: `export async function a(c: ClientConfig) { return await ${CALL}; }`,
      then: `export function a(c: ClientConfig) { return ${CALL}.then((r) => r); }`,
      variable: `export function a(c: ClientConfig) { const r = ${CALL}; return r; }`,
      try: `export function a(c: ClientConfig) { try { return ${CALL}; } catch { return null; } }`,
      conditional: `export function a(c: ClientConfig, x: boolean) { if (x) return ${CALL}; return ${CALL}; }`,
      ternary: `export function a(c: ClientConfig, x: boolean) { return x ? ${CALL} : null; }`,
      'a statement before': `export function a(c: ClientConfig) { log(); return ${CALL}; }`,
      'a statement after': `export function a(c: ClientConfig) { return ${CALL}; log(); }`,
      'no return': `export function a(c: ClientConfig) { ${CALL}; }`,
      'not exported': `function a(c: ClientConfig) { return ${CALL}; }`,
      'not exported arrow': `const a = (c: ClientConfig) => ${CALL};`,
      nested: `export function a(c: ClientConfig) { function inner() { return ${CALL}; } return inner(); }`,
      callback: `export function a(c: ClientConfig) { return [1].map(() => ${CALL}); }`,
      class: `export class A { get(c: ClientConfig) { return ${CALL}; } }`,
      'a factory': `export const make = (c: ClientConfig) => ({ get: () => ${CALL} });`,
      'an arrow with a block': `export const a = (c: ClientConfig) => { return ${CALL}; };`,
      'let': `export let a = (c: ClientConfig) => ${CALL};`,
      'a default parameter': `export function a(c: ClientConfig, x = ${CALL}) { return x; }`,
      'a variable initialiser': `export const a = ${CALL};`,
      'an arrow result transformed': `export const a = (c: ClientConfig) => ${CALL}.then((r) => r);`,
    };
    for (const [name, code] of Object.entries(bad)) expect(shape(code).length, name).toBeGreaterThanOrEqual(1);
  });
  it('the files that define or forward request, and src/schemas/, are not scanned; every other file is (src/index.ts too: it is read by src-content as well)', () => {
    const odd = `export async function a(c: ClientConfig) { const r = await ${CALL}; return r; }`;
    for (const f of ['request.ts', 'parse.ts', 'schemas/account.ts']) expect(shape(odd, f), f).toEqual([]);
    for (const f of ['endpoints.ts', 'errors.ts', 'url.ts', 'accounts.ts', 'nested/x.ts', 'index.ts']) expect(shape(odd, f).length, f).toBe(1);
  });
});

describe('endpoint-shape reads a return type with braces and redundant parentheses (the lexer skips the annotation up to the body)', () => {
  const PRE = `import { request } from './request.ts';\nimport type { ClientConfig } from './request.ts';\nimport { AccountSchema } from './schemas/index.ts';\nimport type { ParseResult } from './errors.ts';\n`;
  const CALL = `request(c, { method: 'GET', route: '/a', schema: AccountSchema })`;
  const shape = (code: string): string[] => scan('endpoints.ts', PRE + code).filter((f) => f.rule === 'endpoint-shape').map((f) => f.text);
  it('a brace in the return type, a parenthesised call and a parenthesised arrow are clean; the same with a statement before the return is not', () => {
    expect(shape(`export function a(c: ClientConfig): Promise<ParseResult<{ readonly id: number }>> { return ${CALL}; }`)).toEqual([]);
    expect(shape(`export function a(c: ClientConfig): Promise<ParseResult<{ readonly id: number; readonly n: { readonly k: string } }>> {\n  return ${CALL};\n}`)).toEqual([]);
    expect(shape(`export function a(c: ClientConfig): { readonly id: number } & Other { return ${CALL}; }`)).toEqual([]);
    expect(shape(`export function a(c: ClientConfig) { return ( ${CALL} ); }`)).toEqual([]);
    expect(shape(`export const a = (c: ClientConfig) => ( ${CALL} );`)).toEqual([]);
    expect(shape(`export function a(c: ClientConfig): Promise<ParseResult<{ readonly id: number }>> { log(); return ${CALL}; }`)).toHaveLength(1);
    expect(shape(`export function a(c: ClientConfig): Promise<ParseResult<{ readonly id: number }>> { return ( ${CALL} ).then((r) => r); }`)).toHaveLength(1);
    expect(shape(`export function a(c: ClientConfig) { return ( ${CALL} ; }`)).toHaveLength(1);
  });
  it('a finding tells the maintainer to name a return type that has braces', () => {
    expect(shape(`export function a(c: ClientConfig) { log(); return ${CALL}; }`)[0]).toContain('name the return type');
  });
});

describe('src-content: src/index.ts only re-exports, and no helper in src/ sits between an endpoint and its caller', () => {
  const PRE = `import { request } from './request.ts';\nimport type { ClientConfig } from './request.ts';\nimport { InvoiceSchema } from './schemas/index.ts';\nimport { getInvoice } from './invoices.ts';\n`;
  const ENDPOINT = `export function getInvoice(c: ClientConfig, id: number, o: { readonly signal?: AbortSignal | undefined } = {}) { return request(c, { method: 'GET', route: '/invoices/{id}', params: { id }, schema: InvoiceSchema, signal: o.signal }); }\n`;
  const NAMES = new Set(['getInvoice']);
  const content = (code: string, file = 'tidy.ts'): string[] => scan(file, PRE + code, NAMES).filter((f) => f.rule === 'src-content').map((f) => f.text);
  const TIDY = `export function getInvoiceTidy(config: ClientConfig, id: number, options = {}) { return getInvoice(config, id, options).then((r) => (r.ok && r.value.memo !== null ? { ok: true, value: { ...r.value, memo: r.value.memo.trim() } } : r)); }`;
  it('controls: the README config helper, a params / route-string builder, an endpoint, type-only code and a private pure function are clean', () => {
    expect(content(`export function withTrace(config: ClientConfig, traceId: string): ClientConfig {\n  return { ...config, headers: { ...config.headers, 'x-trace-id': traceId } };\n}`)).toEqual([]);
    expect(content(`export function invoiceParams(id: number, page: number) { return { id, query: { page } }; }\nexport const invoiceRoute = (id: number): string => '/invoices/' + String(id);`)).toEqual([]);
    expect(content(ENDPOINT, 'invoices.ts')).toEqual([]);
    expect(content(`export interface Row { readonly id: number }\nexport type Rows = readonly Row[];\nfunction twice(n: number) { return n * 2; }\nexport const double = (n: number) => twice(n);`)).toEqual([]);
    expect(content(`export { getInvoice } from './invoices.ts';`)).toEqual([]);
  });
  it('the reviewer\'s one-hop wrapper, with .then, with async / await, with .catch / .finally, a new Promise and a private caller, is a finding', () => {
    expect(content(TIDY), 'then').not.toEqual([]);
    expect(content(`export async function getInvoiceTidy(config: ClientConfig, id: number) { const r = await getInvoice(config, id); return r.ok ? { ok: true, value: { ...r.value, memo: r.value.memo?.trim() ?? '' } } : r; }`).length, 'async / await').toBeGreaterThanOrEqual(2);
    expect(content(`export function a(config: ClientConfig) { return getInvoice(config, 1); }`), 'a bare call').toHaveLength(1);
    expect(content(`export const a = (config: ClientConfig) => getInvoice(config, 1);`), 'an arrow').toHaveLength(1);
    expect(content(`function inner(config: ClientConfig) { return getInvoice(config, 1); }\nexport const a = (config: ClientConfig) => inner(config);`), 'a private caller').toHaveLength(1);
    expect(content(`export function a(p: PromiseLike<number>) { return p.catch(() => 0); }`)).toHaveLength(1);
    expect(content(`export function a(p: PromiseLike<number>) { return p.finally(() => 0); }`)).toHaveLength(1);
    expect(content(`export function a() { return new Promise((r) => r(1)); }`)).toHaveLength(1);
    expect(content(`export function a() { return Promise.resolve(1); }`)).toHaveLength(1);
    expect(content(`export const handler = { run: getInvoice };`), 'passed on as a value').toHaveLength(1);
  });
  it('the same wrapper written in src/index.ts is a finding, and index.ts may hold only export ... from statements', () => {
    expect(content(`export { getInvoice } from './invoices.ts';\n${TIDY}`, 'index.ts').length).toBeGreaterThanOrEqual(1);
    expect(scan('index.ts', "export { a, b } from './a.ts';\nexport type { T } from './a.ts';\nexport * from './b.ts';\nexport type * from './c.ts';\nexport * as ns from './d.ts';\n// a comment\n", NAMES).filter((f) => f.rule === 'src-content')).toEqual([]);
    for (const [name, code] of Object.entries({ function: 'export function f() { return 1; }', const: 'export const x = 1;', import: "import { a } from './a.ts';", 'local list': 'const a = 1;\nexport { a };', default: 'export default 1;', 'a statement': 'log();', type: 'export type T = number;', 'with a body': "export { a } from './a.ts';\nexport const withTrace = (c: ClientConfig) => c;" })) {
      expect(scan('index.ts', code, NAMES).filter((f) => f.rule === 'src-content').length, name).toBeGreaterThanOrEqual(1);
    }
  });
  it('an object KEY that shares an endpoint\'s name (`{ ok: true }`) is not a reference', () => {
    expect(scan('x.ts', 'export type R = { readonly ok: true; readonly getInvoice: 1 };\nexport const a = { ok: true, getInvoice: 1 };', NAMES).filter((f) => f.rule === "src-content")).toEqual([]);
    expect(scan('x.ts', "import { getInvoice } from './invoices.ts';\nexport const a = (x: boolean) => (x ? getInvoice : null);", NAMES).filter((f) => f.rule === "src-content")).toHaveLength(1);
  });
  it('request.ts, parse.ts and src/schemas/ are not read by this rule', () => {
    for (const f of ['request.ts', 'parse.ts', 'schemas/a.ts']) expect(content(`export async function a() { return await x.then(1); }`, f), f).toEqual([]);
  });
  it('the endpoint names are read from the files: a wrapper in ANOTHER file of a tree is a finding (auditTree)', () => {
    const dir = mkdtempSync(join(tmpdir(), 'api-client-guard-'));
    try {
      writeFileSync(join(dir, 'invoices.ts'), `import { request } from './request.ts';\nimport { InvoiceSchema } from './schemas/index.ts';\n${ENDPOINT.replace("import", '')}`);
      writeFileSync(join(dir, 'tidy.ts'), `import { getInvoice } from './invoices.ts';\n${TIDY}\n`);
      const open = auditTree(dir).open.filter((l) => l.startsWith('src-content'));
      expect(open.length).toBeGreaterThanOrEqual(1);
      expect(open.every((l) => l.includes('tidy.ts')), open.join('\n')).toBe(true);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
  // The reference branch is anchored on the IMPORT: an endpoint named like an ordinary word must not make ordinary code a finding.
  const WORD = new Set(['list']);
  const word = (code: string, file = 'helper.ts'): string[] => scan(file, code, WORD).filter((f) => f.rule === 'src-content').map((f) => f.text);
  it('the over-blocked forms are clean with an endpoint named `list`: a parameter, an optional parameter, a type member, a local, a destructuring, a shorthand, an imported type', () => {
    for (const [name, code] of Object.entries({
      parameter: 'export function a(list: readonly number[]) { return list.length; }',
      'optional parameter': 'export function a(list?: readonly number[]) { return list?.length ?? 0; }',
      'type member': 'export interface P { readonly list?: readonly number[]; readonly other: number }',
      'local variable': 'export function a(x: readonly number[]) { const list = x.filter(Boolean); return list.length; }',
      destructuring: 'export function a(p: { readonly list: readonly number[] }) { const { list } = p; return list.length; }',
      shorthand: 'export function a(list: readonly number[]) { return { list }; }',
      'imported type': "import type { list } from './types.ts';\nexport function a(x: list) { return x; }",
      'inline type import': "import { type list } from './types.ts';\nexport function a(x: list) { return x; }",
      'a value of that name from a module that is not relative': "import { list } from 'node:util';\nexport const a = () => list;",
    })) expect(word(code), name).toEqual([]);
  });
  it('a one-hop wrapper that imports an endpoint and calls it is a finding, whatever the form: call, callback, alias, namespace, local export; type-only uses stay clean', () => {
    const imp = "import { getInvoice } from './invoices.ts';\nimport type { ClientConfig } from './request.ts';\n";
    const found = (code: string, pre = imp): string[] => scan('tidy.ts', pre + code, NAMES).filter((f) => f.rule === 'src-content').map((f) => f.text);
    expect(found('export const again = (c: ClientConfig, id: number) => { return getInvoice(c, id); };'), 'call under another name').toHaveLength(1);
    expect(found('export const all = (c: ClientConfig) => [1, 2].map((id) => getInvoice(c, id));'), 'call in a callback').toHaveLength(1);
    expect(found('export const run = [getInvoice];'), 'in an array').toHaveLength(1);
    expect(found('export const run = (f: unknown) => f ?? getInvoice;'), 'as an operand').toHaveLength(1);
    expect(found('export const g = getInvoice;'), 'assigned').toHaveLength(1);
    expect(found('export { getInvoice as getInvoiceToo };'), 'a local export under another name').toHaveLength(1);
    expect(found('export const again = (c: ClientConfig) => gi(c, 1);', "import { getInvoice as gi } from './invoices.ts';\n").length, 'an alias').toBeGreaterThanOrEqual(1);
    expect(found('export const again = (c: ClientConfig) => inv.getInvoice(c, 1);', "import * as inv from './invoices.ts';\n"), 'a namespace member').toHaveLength(1);
    expect(found('export const all = inv;', "import * as inv from './invoices.ts';\n"), 'a namespace as a value').toHaveLength(1);
    expect(found('export const again = (c: ClientConfig) => getInvoice<number>(c, 1);'), 'a generic call').toHaveLength(1);
    expect(found('export type Fn = typeof getInvoice;'), 'typeof').toEqual([]);
    expect(found('export type Fn = typeof getInvoice;', "import type { getInvoice } from './invoices.ts';\n"), 'type-only import').toEqual([]);
    expect(found('export const k = { getInvoice: 1 };'), 'a key').toEqual([]);
    expect(found('export const v = inv.Other;', "import * as inv from './invoices.ts';\n"), 'a namespace member that is not an endpoint').toEqual([]);
    expect(found('export const again = (c: ClientConfig) => getOther(c, 1);', "import { getOther } from './invoices.ts';\n"), 'another import').toEqual([]);
  });
  it('an endpoint declared in the file may not be called in it', () => {
    const decl = `import { request } from './request.ts';\nimport type { ClientConfig } from './request.ts';\nimport { InvoiceSchema } from './schemas/index.ts';\n${ENDPOINT}`;
    const found = (code: string): string[] => scan('invoices.ts', decl + code).filter((f) => f.rule === 'src-content').map((f) => f.text);
    expect(found('export const again = (c: ClientConfig) => getInvoice(c, 1);'), 'a call').toHaveLength(1);
    expect(found('export const again = (c: ClientConfig) => getInvoice<number>(c, 1);'), 'a generic call').toHaveLength(1);
    expect(found(''), 'the endpoint alone').toEqual([]);
    expect(found('export const k = (getInvoice: number) => getInvoice + 1;'), 'a parameter of that name').toEqual([]);
  });
  // The eleven words an endpoint could be named after, each one added in a scratch file next to the shipped sources.
  for (const name of ['list', 'get', 'search', 'query', 'params', 'path', 'url', 'config', 'options', 'id', 'value']) {
    it(`an endpoint named \`${name}\` makes no finding in the shipped src files`, () => {
      const { files } = walkSources(SRC);
      const sources = new Map(files.map((f) => [f, readFileSync(join(SRC, f), 'utf8')] as const));
      const scratch = `import { request } from './request.ts';\nimport type { ClientConfig } from './request.ts';\nimport { AccountSchema } from './schemas/index.ts';\nexport function ${name}(c: ClientConfig, id: number) { return request(c, { method: 'GET', route: '/things/{id}', params: { id }, schema: AccountSchema }); }\n`;
      sources.set('scratch-endpoint.ts', scratch);
      const names = new Set([...sources].flatMap(([f, src]) => endpointNamesOf(f, src)));
      expect(names.has(name), 'the scratch endpoint is recognised').toBe(true);
      const open = [...sources].flatMap(([f, src]) => scan(f, src, names).filter((x) => x.rule === 'src-content').map((x) => `${x.file}:${x.line} ${x.text}`));
      expect(open).toEqual([]);
    });
  }
  it('request.ts and parse.ts may export only the names they export today: a new exported function, constant, type or re-export there is a finding (rule export-pin)', () => {
    const pins = (code: string, file: string): string[] => scan(file, code, NAMES).filter((f) => f.rule === 'export-pin').map((f) => f.text);
    for (const file of ['request.ts', 'parse.ts']) {
      const pinned = EXPORT_PINS[file] ?? [];
      expect(pinned.length, file).toBeGreaterThan(0);
      expect(pins(pinned.map((n) => `export function ${n}() { return 1; }`).join('\n'), file), `${file}: the pinned names are clean`).toEqual([]);
      for (const [name, code] of Object.entries({
        function: 'export function getInvoiceTidy(c: number) { return c; }',
        'async function': 'export async function tidy() { return 1; }',
        const: 'export const tidy = (c: number) => c;',
        type: 'export type Tidy = number;',
        interface: 'export interface Tidy { readonly a: 1 }',
        'export list': 'function tidy() { return 1; }\nexport { tidy };',
        'export list, alias': `export { ${pinned[0] ?? ''} as tidy };`,
        'export list, a pinned name next to a new one': `export { ${pinned[0] ?? ''}, tidy };`,
        'export list, type': 'export type { Tidy };',
        star: "export * from './url.ts';",
        default: 'export default function () { return 1; }',
      })) expect(pins(code, file).length, `${file}: ${name}`).toBeGreaterThanOrEqual(1);
      expect(pins('function tidy() { return 1; }\nconst k = 1;', file), `${file}: a private function is not an export`).toEqual([]);
    }
    expect(pins('export function tidy() { return 1; }', 'endpoints.ts'), 'another file is not read by this rule').toEqual([]);
  });
  it('the pins are the names the shipped files export, no more and no fewer (a stale pin is a finding too)', () => {
    for (const [file, pinned] of Object.entries(EXPORT_PINS)) {
      const names = [...new Set(exportedNames(lex(readFileSync(join(SRC, file), 'utf8'))).map((e) => e.name))].sort();
      expect(names, file).toEqual([...pinned].sort());
    }
  });
  it('the shipped files pass unchanged', () => {
    expect(auditTree(SRC).open.filter((l) => l.startsWith('src-content'))).toEqual([]);
  });
});

describe('route-literal: route is one plain string literal and its {placeholders} are the keys of params', () => {
  const PRE = `import { request } from './request.ts';\nimport { InvoiceSchema } from './schemas/index.ts';\n`;
  const rule = (spec: string): string[] => scan('endpoints.ts', `${PRE}export function a(c: C, id: string) { return request(c, { method: 'GET', ${spec}, schema: InvoiceSchema }); }`).filter((f) => f.rule === 'route-literal').map((f) => f.text);
  it('controls: a constant route with its params, no params without a placeholder, two placeholders, a string key, a shorthand and a quoted route', () => {
    expect(rule("route: '/invoices/{id}', params: { id }")).toEqual([]);
    expect(rule("route: '/invoices', query: { page: 1 }")).toEqual([]);
    expect(rule("route: \"/o/{org}/i/{id}\", params: { org: 'x', 'id': id }")).toEqual([]);
    expect(rule("params: { id: id }, route: '/invoices/{id}'")).toEqual([]);
  });
  it('a template, a concatenation, an identifier, a call and a no-substitution template are findings', () => {
    expect(rule('route: `/invoices/${id}`')).toHaveLength(1);
    expect(rule("route: '/invoices/' + id")).toHaveLength(1);
    expect(rule('route: ROUTE')).toHaveLength(1);
    expect(rule("route: path('/invoices')")).toHaveLength(1);
    expect(rule('route: `/invoices`')).toHaveLength(1);
  });
  it('a placeholder with no params key, and a params key with no placeholder, are findings (either way round)', () => {
    expect(rule("route: '/invoices/{id}'")[0]).toContain('{id}');
    expect(rule("route: '/invoices/{id}', params: { other: id }").length).toBe(2);
    expect(rule("route: '/invoices', params: { id }")[0]).toContain('id');
    expect(rule("route: '/invoices/{id}', params: ids")).toHaveLength(1);
    expect(rule("route: '/invoices/{id}', params: { ...ids }")).toHaveLength(1);
  });
  it('the shipped endpoints pass', () => {
    expect(auditTree(SRC).open.filter((l) => l.startsWith('route-literal'))).toEqual([]);
  });
});

describe('an optional key is refused with ONE message that says what to do instead (the guard and the schema walk say the same)', () => {
  it('.optional(), .nullish(), z.optional( in a schema file are findings whose text is the refusal, not "add it to ZOD_MEMBERS"', () => {
    for (const code of ['export const S = z.strictObject({ a: z.string().optional() });', 'export const S = z.strictObject({ a: z.string().nullish() });', 'export const S = z.strictObject({ a: z.optional(z.string()) });']) {
      const f = scan('schemas/s.ts', `import { z } from 'zod';\n${code}`).filter((x) => x.rule === 'zod-loose' || x.rule === 'zod-member');
      expect(f.length, code).toBeGreaterThanOrEqual(1);
      for (const x of f) {
        expect(x.text, code).toContain('always send the key, null when empty');
        expect(x.text, code).not.toContain('add it to ZOD_MEMBERS');
      }
    }
  });
});
