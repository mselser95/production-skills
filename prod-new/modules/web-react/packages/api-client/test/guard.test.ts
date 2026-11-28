// provenance: candidate; ttl: 2027-06-30; subject: the package source reads a response body in one place, carries no type assertion, float coercion, any, console or foreign import, and its manifest and tsconfig stay pinned
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, posix } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { z } from 'zod';
import { lex } from './lexer.ts';
import type { Token } from './lexer.ts';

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
// ZOD, an allow-list, in THREE layers (a deny-list of spellings is how `DecimalString.catch('0')` got through):
//  1. After `z.` in src/ only the members ZOD_MEMBERS, and down a call chain that starts at one only ZOD_METHODS.
//  2. In files under src/schemas/ EVERY member name (`x.name`, `x?.name`, on ANY receiver, a named schema included) must
//     be a ZOD_METHODS entry or a SCHEMA_NON_ZOD_MEMBERS entry, and a computed member (`x[...]`) is a finding. So
//     `AccountSchema.partial()`, `DecimalString.catch('0')`, `.loose()`, `.default()`, `.extend()`, `.or()`,
//     `.optional()` are findings in a schema file whatever they are called on.
//  3. In every OTHER src/ file (an endpoint building a schema inline: `parseResponse(AccountSchema.partial(), ...)`) a
//     member whose name is a zod schema member (ZOD_SCHEMA_NAMES) is a finding unless it is a ZOD_METHODS entry or an
//     OUTSIDE_SCHEMA_OK entry. ZOD_SCHEMA_NAMES is READ FROM THE INSTALLED zod at test time (the own and inherited
//     member names of a wide set of real schema instances, see zodSchemaNames), not typed here: a method a later zod
//     adds is refused by default, not allowed by omission. This rule is by NAME because a schema reaches a function
//     under any parameter name; its false positives are the short OUTSIDE_SCHEMA_OK list.
// Findings say how to extend. test/schema-walk.test.ts is the RUNTIME backstop: it walks the exported schema objects
// and fails on a relaxed one even if every text rule here were fooled.
export const ZOD_MEMBERS: ReadonlySet<string> = new Set([
  'strictObject', // objects that refuse an unknown key
  'string', // strings; decimals and timestamps stay strings
  'int', // safe integers
  'array', // lists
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
/** Zod schema member names that src/ files OTHER than src/schemas/ use on non-schema values today. */
export const OUTSIDE_SCHEMA_OK: ReadonlyMap<string, string> = new Map([
  ['parse', 'JSON.parse in parse.ts: the one JSON parse of the package'],
  ['safeParse', 'schema.safeParse in parse.ts: the one call that applies a schema to a body'],
  ['trim', 'string.trim() in parse.ts (content type, empty body)'],
  ['toLowerCase', 'string.toLowerCase() in parse.ts (content type)'],
  ['length', 'array/string length in url.ts'],
  ['startsWith', 'string.startsWith in url.ts (route and path checks)'],
  ['size', 'URLSearchParams.size in url.ts (the pair count)'],
  ['url', 'built.url in request.ts: the string the URL builder returns'],
]);

/** Every member name of a wide set of real zod 4 schema instances (own and inherited), read from the installed library. */
export function zodSchemaNames(): ReadonlySet<string> {
  const str = z.string();
  const instances: unknown[] = [
    str, z.int(), z.number(), z.boolean(), z.bigint(), z.date(), z.literal('a'), z.enum(['a']), z.any(), z.unknown(), z.never(), z.null(),
    z.object({}), z.strictObject({}), z.looseObject({}), z.array(str), z.tuple([str]), z.record(str, str), z.map(str, str), z.set(str),
    z.union([str, str]), z.intersection(str, str), z.discriminatedUnion('t', [z.strictObject({ t: z.literal('a') })]), z.lazy(() => str),
    z.iso.datetime(), z.iso.date(), z.email(), z.url(), z.uuid(), z.coerce.number(), z.stringbool(), z.json(), z.file(), z.templateLiteral(['a']), z.custom(() => true),
    str.optional(), str.nullable(), str.nullish(), str.default('a'), str.prefault('a'), str.catch('a'), str.readonly(), str.brand('a'),
    str.transform((v) => v), str.pipe(str), str.refine(() => true), str.array(), str.or(str), str.and(str), str.nonoptional(),
  ];
  const names = new Set<string>();
  for (const inst of instances) {
    for (let o: object | null = typeof inst === 'object' ? inst : null; o !== null && o !== Object.prototype; o = Object.getPrototypeOf(o) as object | null) {
      for (const k of Object.getOwnPropertyNames(o)) if (k !== 'constructor' && /^[A-Za-z][A-Za-z0-9]*$/.test(k)) names.add(k);
    }
  }
  return names;
}
export const ZOD_SCHEMA_NAMES: ReadonlySet<string> = zodSchemaNames();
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

export function specifierKind(file: string, spec: string): 'import-outside-src' | 'import-ext' | 'import-bare' | null {
  if (spec.startsWith('./') || spec.startsWith('../')) {
    const resolved = posix.normalize(posix.join(posix.dirname(file), spec));
    if (resolved.startsWith('..')) return 'import-outside-src';
    return resolved.endsWith('.ts') ? null : 'import-ext';
  }
  return BARE_ALLOW.includes(spec) ? null : 'import-bare';
}

/** Findings for one file. `file` is the path relative to src/, with forward slashes. */
export function scan(file: string, source: string): Finding[] {
  const out: Finding[] = [];
  const t = lex(source);
  const add = (rule: string, tok: Token | undefined, text: string): void => void out.push({ rule, file, line: tok?.line ?? 0, text });
  const counts = { fetchCall: 0, textCall: 0, specBody: 0, jsonParse: 0, jsonStringify: 0 };
  for (const u of zodUses(t)) add('zod-loose', u.tok, `${u.text} is not on the zod allow-list: add it to ZOD_MEMBERS / ZOD_METHODS in test/guard.test.ts with a reason`);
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
      if (afterDot && ZOD_BANNED.has(name)) add('zod-loose', tok, name);
      // After `z.` (and `z.iso.`) the member is checked by zodUses; any other member is checked by layer 2 or 3.
      const zRooted = isIdent(t[k - 2], 'z') || (isIdent(t[k - 2], 'iso') && isIdent(t[k - 4], 'z'));
      if (afterDot && !zRooted && !ZOD_METHODS.has(name)) {
        if (file.startsWith('schemas/')) {
          if (!SCHEMA_NON_ZOD_MEMBERS.has(name)) add('zod-member', tok, `.${name} in a schema file is not a ZOD_METHODS entry or a SCHEMA_NON_ZOD_MEMBERS entry: a zod method that relaxes a schema (.catch, .default, .optional, .partial, .loose, .extend, .or, ...) is refused on ANY receiver, a named schema included; extend ZOD_METHODS (a zod method) or SCHEMA_NON_ZOD_MEMBERS (a plain value's member) in test/guard.test.ts with a reason and a control`);
        } else if (ZOD_SCHEMA_NAMES.has(name) && !OUTSIDE_SCHEMA_OK.has(name)) add('zod-member', tok, `.${name} is the name of a zod schema member and may relax a schema: build schemas in src/schemas/ only and pass them by name; extend OUTSIDE_SCHEMA_OK (a plain value's member) or ZOD_METHODS in test/guard.test.ts with a reason and a control`);
      }
    } else if (tok.kind === 'punct') {
      const p = tok.text;
      if (p === '[' && file.startsWith('schemas/') && endsValue(prev)) add('zod-member', tok, 'a computed member access `x[...]` in a schema file: a member name that is not written out cannot be checked against the allow-list');
      if (p === ';' || (p === '}' && false)) inModuleStmt = false;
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
      if (viaFrom && spec === 'zod') {
        let s0 = k - 2;
        while (s0 > 0 && !isIdent(t[s0], 'import') && !isIdent(t[s0], 'export')) s0--;
        const clause = t.slice(s0, k - 1).map((x) => x.text).join(' ');
        if (!['import { z }', 'import type { z }'].includes(clause)) add('zod-import', tok, `${clause} (only \`import { z } from 'zod'\` and \`import type { z } from 'zod'\` are accepted)`);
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
  for (const f of files) for (const x of scan(f, readFileSync(join(root, f), 'utf8'))) open.push(`${x.rule} ${x.file}:${x.line} ${x.text}`);
  return { files, open };
}

export const SHIPPED_SCRIPTS: Record<string, string> = { test: 'vitest run', typecheck: 'tsc -p tsconfig.json' };
export const REQUIRED_TESTS = ['parse.test.ts', 'request.test.ts', 'replay.test.ts', 'schemas.test.ts', 'schema-walk.test.ts', 'errors.test.ts', 'properties.test.ts', 'guard.test.ts', 'readme.test.ts'];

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

const SRC = fileURLToPath(new URL('../src/', import.meta.url));
const PKG = fileURLToPath(new URL('../', import.meta.url));
const rulesAll = (src: string, file = 'x.ts'): string[] => scan(file, src).map((f) => f.rule);
/** The per-call rules only: the exactly-one count rules of parse.ts and request.ts are checked with rulesAll. */
const rules = (src: string, file = 'x.ts'): string[] => rulesAll(src, file).filter((r) => !r.endsWith('-count'));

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
    expect(rules('import { z } from "zod";\nimport type { A } from "./a.ts";\nexport { b as c } from "./b.ts";\nexport const f = (x: Array<number>, y: string | null): string => `${y}${x.length}`;\n')).toEqual([]);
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
    expect(rules('import { z } from "zod";\nimport { a as b } from "./a.ts";\nexport { c as d };\nexport type { E as F } from "./e.ts";\n')).toEqual([]);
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
      'z.iso.date()', 'z.iso.time()', 'z.iso.duration()', 'z.literal("a")', 'z.enum(["a"])', 'z.union([z.string()])', 'z.array(z.string()).nonempty()', 'z.int().multipleOf(2)', "z['any']()", 'z.strictObject({}).extend({})',
    ]) expect(z(code), code).toContain('zod-loose');
  });
  it('every shipped form is clean (control), and the allow-lists are exactly what is listed', () => {
    for (const code of [
      'z.strictObject({ a: z.int().positive(), b: z.string().min(1).max(200), c: z.string().max(128).regex(/x/), d: z.string().min(1).nullable(), e: z.int().nonnegative(), f: z.iso.datetime(), g: z.array(z.string()) })',
      'z.strictObject({}).superRefine((v, ctx) => { ctx.addIssue({ code: "custom", path: ["a"], message: "m" }); })',
    ]) expect(z(code), code).toEqual([]);
    expect(rules('export type A = z.output<typeof S>; function f<T extends z.ZodType>(e: z.ZodError, t: T) {}', 'schemas/a.ts')).toEqual([]);
    expect([...ZOD_MEMBERS].sort()).toEqual(['ZodError', 'ZodType', 'array', 'int', 'iso', 'output', 'strictObject', 'string']);
    expect([...ZOD_METHODS].sort()).toEqual(['max', 'min', 'nonnegative', 'nullable', 'positive', 'regex', 'superRefine']);
    expect([...ZOD_ISO]).toEqual(['datetime']);
  });
  it('a finding says how to extend the list', () => {
    expect(scan('schemas/a.ts', 'const s = z.any();')[0]?.text).toContain('ZOD_MEMBERS');
  });
  it('a named import from zod other than `z` is a finding (the namespace rule cannot be walked around)', () => {
    expect(rules('import { z } from "zod";\nimport type { z as zz } from "zod";')).toEqual(['zod-import']);
    expect(rules('import { string } from "zod";')).toEqual(['zod-import']);
    expect(rules('import { z } from "zod";')).toEqual([]);
  });
});

describe('zod: a chain on a NAMED schema is checked too (the reviewer\'s seven forms), inside and outside src/schemas/', () => {
  const SEVEN = ["DecimalString.catch('0')", 'AccountSchema.loose()', 'AccountSchema.partial()', "DecimalString.default('0')", 'AccountSchema.extend({ ssn: z.string() })', 'AccountSchema.or(z.int())', 'AccountSchema.optional()'];
  const inside = (code: string): string[] => rules(`export const X = ${code};`, 'schemas/a.ts');
  const inEndpoint = (code: string, file = 'endpoints.ts'): string[] => rules(`const r = parseResponse(${code}, res, { endpoint: 'GET /a' });`, file);
  it('control: the shipped forms are clean in a schema file and in an endpoint', () => {
    expect(inside('z.strictObject({ a: DecimalString, b: AccountSchema.min(1) })')).toEqual([]);
    expect(inEndpoint('AccountSchema')).toEqual([]);
    expect(inEndpoint('pageOf(AccountSchema)')).toEqual([]);
    expect(rules('const q = schema.safeParse(JSON.parse(t)); const n = s.trim().toLowerCase().length;', 'parse.ts')).toEqual([]);
  });
  it('each of the seven forms is a finding inside src/schemas/', () => {
    for (const code of SEVEN) expect(inside(code), code).toContain('zod-member');
  });
  it('each of the seven forms is a finding inline in an endpoint and in the other src files', () => {
    for (const code of SEVEN) for (const file of ['endpoints.ts', 'request.ts', 'parse.ts']) expect(inEndpoint(code, file), `${file}: ${code}`).toContain('zod-member');
  });
  it('a computed member in a schema file is a finding; an array literal is not', () => {
    expect(inside("AccountSchema['catch']('0')")).toContain('zod-member');
    expect(inside('z.array(z.string())').concat(rules('const a = [1, 2]; const b = f(a);', 'schemas/a.ts'))).toEqual([]);
  });
  it('the zod names are READ FROM THE LIBRARY: a method no list mentions is refused by default', () => {
    for (const n of ['catch', 'default', 'prefault', 'loose', 'passthrough', 'partial', 'optional', 'nullish', 'or', 'and', 'pipe', 'transform', 'overwrite', 'extend', 'omit', 'pick', 'catchall', 'strip', 'unwrap', 'refine', 'nonoptional', 'required', 'readonly', 'brand', 'check']) {
      expect(ZOD_SCHEMA_NAMES.has(n), n).toBe(true);
    }
    expect(ZOD_SCHEMA_NAMES.size).toBeGreaterThan(100);
    // every allow-list entry is a real zod name or is justified as a non-zod member
    for (const m of ZOD_METHODS) expect(ZOD_SCHEMA_NAMES.has(m), m).toBe(true);
    for (const [n, why] of [...SCHEMA_NON_ZOD_MEMBERS, ...OUTSIDE_SCHEMA_OK]) expect(why.length, n).toBeGreaterThan(10);
    expect(rules('const q = a.someFutureZodMethod();', 'schemas/a.ts')).toContain('zod-member');
    expect(rules('const q = a.someFutureZodMethod();', 'url.ts')).toEqual([]);
  });
  it('a finding says how to extend the list', () => {
    expect(scan('schemas/a.ts', 'const s = A.partial();')[0]?.text).toContain('SCHEMA_NON_ZOD_MEMBERS');
    expect(scan('endpoints.ts', 'const s = A.partial();')[0]?.text).toContain('OUTSIDE_SCHEMA_OK');
  });
  it('the src member names that look like zod members are exactly the listed ones (no stale entry in OUTSIDE_SCHEMA_OK)', () => {
    const seen = new Set<string>();
    const { files } = walkSources(SRC);
    for (const f of files.filter((x) => !x.startsWith('schemas/'))) {
      const t = lex(readFileSync(join(SRC, f), 'utf8'));
      t.forEach((tok, k) => { if (tok.kind === 'id' && (isP(t[k - 1], '.') || isP(t[k - 1], '?.')) && OUTSIDE_SCHEMA_OK.has(tok.text)) seen.add(tok.text); });
    }
    expect([...seen].sort()).toEqual([...OUTSIDE_SCHEMA_OK.keys()].sort());
  });
});

describe('zod import: exactly `import { z } from "zod"` (and the type-only form)', () => {
  it('a namespace import, an alias, another name and a default import are findings; the two accepted forms are clean', () => {
    expect(rules('import * as z from "zod";')).toEqual(['zod-import']);
    expect(rules('import type * as z from "zod";')).toContain('zod-import');
    expect(rules('import zod from "zod";')).toEqual(['zod-import']);
    expect(rules('import { z as zz } from "zod";')).toEqual(['zod-import']);
    expect(rules('import { z } from "zod";')).toEqual([]);
    expect(rules('import type { z } from "zod";')).toEqual([]);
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
