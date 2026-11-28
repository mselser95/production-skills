import { readdirSync } from 'node:fs';
import { join } from 'node:path';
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

interface Def { readonly type: string; readonly shape?: Readonly<Record<string, z.ZodType>>; readonly element?: z.ZodType; readonly innerType?: z.ZodType; readonly catchall?: z.ZodType; readonly coerce?: boolean; readonly checks?: readonly { readonly _zod: { readonly def: { readonly check: string } } }[] }

const defOf = (s: z.ZodType): Def => (s as unknown as { _zod: { def: Def } })._zod.def;
const LEAVES = new Set(['string', 'number']);

/** Every way the schema is looser than "strict, no default, no catch, no transform": one line per problem, `[]` when none. */
export function relaxations(schema: z.ZodType, allowed: readonly Allowed[], path = '$'): string[] {
  const def = defOf(schema);
  const out: string[] = [];
  const here = (what: string): void => void out.push(`${path}: ${what}`);
  for (const c of def.checks ?? []) if (c._zod.def.check === 'overwrite') here('an overwrite check (it rewrites the value)');
  if (def.type === 'object') {
    if (def.catchall === undefined || defOf(def.catchall).type !== 'never') here('an object that does not refuse an unknown key (not strict)');
    for (const [key, child] of Object.entries(def.shape ?? {})) out.push(...relaxations(child, allowed, `${path}.${key}`));
  } else if (def.type === 'array') {
    if (def.element === undefined) here('an array with no element schema');
    else out.push(...relaxations(def.element, allowed, `${path}[]`));
  } else if (LEAVES.has(def.type)) {
    if (def.coerce === true) here(`a coercing ${def.type}`);
  } else if (def.type === 'nullable' && allowed.some((a) => a.path === path && a.kind === 'nullable')) {
    if (def.innerType === undefined) here('a nullable with no inner schema');
    else out.push(...relaxations(def.innerType, allowed, path));
  } else {
    here(`a '${def.type}' node (not on the allow-list for this path)`);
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

const isFactoryExample = (v: unknown): v is { factory: (item: z.ZodType) => z.ZodType; example: z.ZodType } => typeof v === 'object' && v !== null && 'factory' in v && 'example' in v && typeof v.factory === 'function' && isSchema(v.example);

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
export function walkModules(modules: readonly SchemaModule[], allowed: readonly Allowed[]): { problems: string[]; walked: string[] } {
  const problems: string[] = [];
  const walked: string[] = [];
  const seen = new Set<unknown>();
  const declared = new Set<unknown>();
  const check = (label: string, schema: z.ZodType): void => {
    walked.push(label);
    if (seen.has(schema)) return;
    seen.add(schema);
    for (const line of relaxations(schema, allowed)) problems.push(`${label} ${hint(line)}`);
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
  return { problems, walked };
}
