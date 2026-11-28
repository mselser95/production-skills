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
