import { readdirSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { z } from 'zod';

// The RUNTIME walk of a zod schema (zod 4, `schema._zod.def`: the documented introspection of zod core, the one the
// library's own "for library authors" guide describes; `def.type` is the node kind, `shape` / `element` / `innerType` /
// `catchall` its children). It does not depend on how a schema was spelled in a source file, so a relaxed schema fails
// whatever a text rule let through. PINNED to the zod version below: another version may rename these fields, and the
// walk is then re-read against its typings, not patched until green.
export const WALKED_ZOD_VERSION = { major: 4, minor: 6, patch: 7 } as const;

export interface Allowed {
  /** `$` is the root, `.key` an object member, `[]` an array element. */
  readonly path: string;
  /** The wrapper kind that is allowed at that path. */
  readonly kind: 'nullable';
  readonly reason: string;
}

interface Def { readonly type: string; readonly values?: readonly unknown[]; readonly entries?: Readonly<Record<string, unknown>>; readonly shape?: Readonly<Record<string, z.ZodType>>; readonly element?: z.ZodType; readonly innerType?: z.ZodType; readonly catchall?: z.ZodType; readonly coerce?: boolean; readonly checks?: readonly { readonly _zod: { readonly def: { readonly check: string } } }[] }

const defOf = (s: z.ZodType): Def => (s as unknown as { _zod: { def: Def } })._zod.def;
// THE LEAF KINDS (list 2 of 2 for a new kind: the other is ZOD_MEMBERS in test/guard.test.ts, which lets `z.<kind>` be
// written in a schema file). A kind listed here is walked as a STRICT leaf: not coercing, and, for `literal` and `enum`,
// holding only primitives (below). A kind that is on neither list is refused by the guard and by this walk.
//   string, number (`z.int()` is a number node) ... no coercion.   boolean ... no coercion: "true", 1, null are refused.
//   literal ... every value is a string, a number or a boolean (not null, undefined, a bigint, an object).
//   enum ... every member is a string.
export const LEAF_KINDS: readonly string[] = ['string', 'number', 'boolean', 'literal', 'enum'];
const LEAVES = new Set(LEAF_KINDS);
// Kinds that are refused on purpose, each with the reason the message gives (the same names as the README).
const REFUSED_KINDS: Readonly<Record<string, string>> = {
  union: 'a union accepts more than one shape',
  optional: 'an optional field accepts a missing key',
  record: 'a record accepts any key',
  any: 'any accepts everything',
  unknown: 'unknown accepts everything',
  date: 'a date is a Date object, a timestamp stays an ISO string',
  bigint: 'a bigint is not a JSON value',
  default: 'a default fills in a missing value',
  catch: 'a catch hides a bad value',
  transform: 'a transform rewrites a value',
  pipe: 'a pipe can rewrite a value',
};
/** The one message for an optional key (also the guard's): the README, "Optional fields", says the same. */
export const OPTIONAL_REFUSED = 'this client refuses optional keys (a key the API sometimes omits): ask the API to always send the key, null when empty, and declare it `.nullable()` (README, "Optional fields")';
const isPrimitiveLiteral = (v: unknown): boolean => typeof v === 'string' || typeof v === 'number' || typeof v === 'boolean';

/** Every way the schema is looser than "strict, no default, no catch, no transform": one line per problem, `[]` when none. */
export function relaxations(schema: z.ZodType, allowed: readonly Allowed[], path = '$', used?: Set<string>): string[] {
  const def = defOf(schema);
  const out: string[] = [];
  const here = (what: string): void => void out.push(`${path}: ${what}`);
  for (const c of def.checks ?? []) if (c._zod.def.check === 'overwrite') here('an overwrite check (it rewrites the value)');
  if (def.type === 'object') {
    if (def.catchall === undefined || defOf(def.catchall).type !== 'never') here('an object that does not refuse an unknown key (not strict)');
    for (const [key, child] of Object.entries(def.shape ?? {})) out.push(...relaxations(child, allowed, `${path}.${key}`, used));
  } else if (def.type === 'array') {
    if (def.element === undefined) here('an array with no element schema');
    else out.push(...relaxations(def.element, allowed, `${path}[]`, used));
  } else if (LEAVES.has(def.type)) {
    if (def.coerce === true) here(`a coercing ${def.type}`);
    if (def.type === 'literal' && (def.values === undefined || def.values.length === 0 || !def.values.every(isPrimitiveLiteral))) here('a literal whose value is not a string, a number or a boolean');
    if (def.type === 'enum' && (def.entries === undefined || Object.keys(def.entries).length === 0 || !Object.values(def.entries).every((v) => typeof v === 'string'))) here('an enum with a member that is not a string');
  } else if (def.type === 'nullable' && allowed.some((a) => a.path === path && a.kind === 'nullable')) {
    used?.add(path);
    if (def.innerType === undefined) here('a nullable with no inner schema');
    else out.push(...relaxations(def.innerType, allowed, path, used));
  } else if (def.type !== 'nullable' && Object.hasOwn(REFUSED_KINDS, def.type)) {
    here(`a '${def.type}' node is refused: ${REFUSED_KINDS[def.type]}; ${def.type === 'optional' ? OPTIONAL_REFUSED : `the supported kinds are an object, an array, ${LEAF_KINDS.join(', ')} and an allow-listed nullable (README, "Leaf kinds")`}`);
  } else {
    here(`a '${def.type}' node (not on the allow-list for this path)${def.type === 'nullable' ? '' : `; a strict leaf kind of its own needs '${def.type}' on LEAF_KINDS in test/schema-walk.ts (README, "Leaf kinds")`}`);
  }
  return out;
}

// ---- DISCOVERY: every `*.ts` file under src/schemas/ (read from the directory, at any depth), every export of each.

/** An export that is a zod schema. */
export const isSchema = (v: unknown): v is z.ZodType => typeof v === 'object' && v !== null && '_zod' in v;

/** The `*.ts` files under `dir`, as sorted paths relative to it with forward slashes. */
export function listSchemaFiles(dir: string, rel = ''): string[] {
  const out: string[] = [];
  for (const e of readdirSync(join(dir, rel), { withFileTypes: true })) {
    const key = rel === '' ? e.name : `${rel}/${e.name}`;
    if (e.isDirectory()) out.push(...listSchemaFiles(dir, key));
    else if (e.name.endsWith('.ts')) out.push(key);
  }
  return out.sort();
}

export interface SchemaModule { readonly file: string; readonly exports: Readonly<Record<string, unknown>> }

/** The reserved export of a schema file that declares its factories: `[{ factory, example }]`, applied and walked. */
export const FACTORY_EXPORT = 'FACTORY_EXAMPLES';

export const isFactoryExample = (v: unknown): v is { factory: (item: z.ZodType) => z.ZodType; example: z.ZodType } => typeof v === 'object' && v !== null && 'factory' in v && 'example' in v && typeof v.factory === 'function' && isSchema(v.example);

function hint(line: string): string {
  const path = line.slice(0, line.indexOf(': '));
  return line.includes("'nullable' node") ? `${line}; if this nullable is intended, add { path: '${path}', kind: 'nullable', reason: '<why the API sends null here>' } to ALLOWED in test/schema-walk.test.ts` : line;
}

/**
 * Walk every export of every module. A schema is walked; the declared factories (the FACTORY_EXAMPLES export of any
 * module) are applied to their example and the result is walked; a number, string, boolean or RegExp is a constant.
 * Anything else (a plain object, an array, a function that is not a declared factory, a class) is a PROBLEM: nothing
 * escapes the walk by being exported in an unexpected shape.
 */
export function walkModules(modules: readonly SchemaModule[], allowed: readonly Allowed[]): { problems: string[]; walked: string[]; used: string[] } {
  const problems: string[] = [];
  const walked: string[] = [];
  const seen = new Set<unknown>();
  const used = new Set<string>();
  const declared = new Set<unknown>();
  const check = (label: string, schema: z.ZodType): void => {
    walked.push(label);
    if (seen.has(schema)) return;
    seen.add(schema);
    for (const line of relaxations(schema, allowed, '$', used)) problems.push(`${label} ${hint(line)}`);
  };
  for (const m of modules) {
    const list = m.exports[FACTORY_EXPORT];
    if (list === undefined) continue;
    if (!Array.isArray(list) || !list.every(isFactoryExample)) problems.push(`${m.file}#${FACTORY_EXPORT}: must be an array of { factory, example } (a function and a schema)`);
    else for (const f of list) declared.add(f.factory);
  }
  for (const m of modules) {
    for (const [name, value] of Object.entries(m.exports)) {
      const label = `${m.file}#${name}`;
      if (name === FACTORY_EXPORT) {
        if (Array.isArray(value)) for (const f of value) if (isFactoryExample(f)) check(`${label}[${f.factory.name}(example)]`, f.factory(f.example));
      } else if (isSchema(value)) check(label, value);
      else if (typeof value === 'function') {
        if (!declared.has(value)) problems.push(`${label}: an exported function that is not a declared factory: list it in ${FACTORY_EXPORT} of its schema file with an example argument, or do not export it from src/schemas/`);
      } else if (typeof value === 'number' || typeof value === 'string' || typeof value === 'boolean' || value instanceof RegExp) {
        continue;
      } else problems.push(`${label}: an export that is neither a schema, a declared factory nor a constant (${Array.isArray(value) ? 'an array' : typeof value}): it escapes the walk`);
    }
  }
  return { problems, walked, used: [...used].sort() };
}

/**
 * The ALLOWED entries that match no node of any walked schema: a stale entry (a field renamed or removed, a typo) stays
 * a silent permission otherwise. One line per entry, naming it; `[]` when every entry is used.
 */
export function staleAllowed(modules: readonly SchemaModule[], allowed: readonly Allowed[]): string[] {
  const { used } = walkModules(modules, allowed);
  return allowed.filter((a) => !used.includes(a.path)).map((a) => `stale ALLOWED entry { path: '${a.path}', kind: '${a.kind}' }: no walked schema has a nullable at that path; remove it from ALLOWED in test/schema-walk.test.ts or fix its path`);
}

/** Import every `*.ts` file under `dir` (found by reading the directory, at any depth). */
export async function loadSchemaModules(dir: string): Promise<SchemaModule[]> {
  return Promise.all(listSchemaFiles(dir).map(async (file) => ({ file, exports: (await import(/* @vite-ignore */ pathToFileURL(join(dir, file)).href)) as Record<string, unknown> })));
}

/** The schema node at a body path (`.key`, `[i]` steps), looking through a nullable; `undefined` when the path leaves the schema. */
export function schemaAt(schema: z.ZodType, path: readonly (string | number)[]): z.ZodType | undefined {
  let cur: z.ZodType | undefined = schema;
  for (const step of path) {
    while (cur !== undefined && defOf(cur).type === 'nullable') cur = defOf(cur).innerType;
    if (cur === undefined) return undefined;
    const d = defOf(cur);
    cur = typeof step === 'number' ? d.element : d.shape?.[step];
  }
  while (cur !== undefined && defOf(cur).type === 'nullable') cur = defOf(cur).innerType;
  return cur;
}

/** The def kind of a node and its closed value set (enum members, literal values), or null for another kind. */
export function closedValues(schema: z.ZodType | undefined): { kind: 'enum' | 'literal'; values: readonly unknown[] } | null {
  if (schema === undefined) return null;
  const d = defOf(schema);
  if (d.type === 'enum') return { kind: 'enum', values: Object.values(d.entries ?? {}) };
  if (d.type === 'literal') return { kind: 'literal', values: d.values ?? [] };
  return null;
}
export const kindAt = (schema: z.ZodType | undefined): string => (schema === undefined ? 'none' : defOf(schema).type);

/**
 * A stable text for the SHAPE of a schema (kinds, keys, checks with their parameters, refinement source), so that
 * `pageOf(AccountSchema)` and `AccountPageSchema` compare equal while two different schemas do not.
 */
export function signature(schema: z.ZodType): string {
  const d = defOf(schema);
  const checks = (d.checks ?? []).map((c) => JSON.stringify(c._zod.def, (_k, v: unknown) => (typeof v === 'function' ? v.toString() : v instanceof RegExp ? String(v) : v))).join('|');
  const inner = d.shape !== undefined ? `{${Object.entries(d.shape).map(([k, v]) => `${k}:${signature(v)}`).join(',')}}` : d.element !== undefined ? `[${signature(d.element)}]` : d.innerType !== undefined ? `?${signature(d.innerType)}` : JSON.stringify(d.values ?? d.entries ?? null);
  return `${d.type}${inner}<${checks}>`;
}
