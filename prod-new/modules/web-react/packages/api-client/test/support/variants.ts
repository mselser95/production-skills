import type { ApiError } from '../../src/index.ts';
import type { Json } from '../helpers.ts';

// The ONE generator of bad variants of a good body, shared by test/replay.test.ts (what a SCHEMA does with each) and
// test/endpoints.test.ts (what an ENDPOINT FUNCTION does with each). Not a test file. A second generator would drift
// from this one, so neither test writes its own.

export type Step = string | number;
export const EXTRA_KEY = 'extraFieldFromServer';

/** `$.items[0].note`: the path of a node, one `[i]` per array index. */
export const fmt = (path: readonly Step[]): string => path.reduce<string>((acc, s) => (typeof s === 'number' ? `${acc}[${s}]` : `${acc}.${s}`), '$');

/**
 * THE PATH GRAMMAR of every list a maintainer edits (ALLOWED in test/schema-walk.test.ts, `nullable` of TARGETS and of ENDPOINTS):
 * `$` is the root, `.key` an object member and `[]` EVERY element of an array: `$.items[].note`, never `$.items[0].note`.
 */
export const gram = (path: readonly Step[]): string => fmt(path).replace(/\[\d+\]/g, '[]');

export const isObj = (v: Json): v is { [k: string]: Json } => typeof v === 'object' && v !== null && !Array.isArray(v);

/** Every node (objects, arrays, leaves) of a body, with its path. */
export function nodes(v: Json, path: Step[] = []): { path: Step[]; value: Json }[] {
  const out = [{ path, value: v }];
  if (Array.isArray(v)) v.forEach((x, i) => out.push(...nodes(x, [...path, i])));
  else if (isObj(v)) for (const [k, x] of Object.entries(v)) out.push(...nodes(x, [...path, k]));
  return out;
}

export function replaceAt(root: Json, path: readonly Step[], make: (old: Json) => Json | undefined): Json {
  if (path.length === 0) return make(root) ?? null;
  const copy = structuredClone(root);
  let cur: Json = copy;
  for (const s of path.slice(0, -1)) cur = Array.isArray(cur) ? (cur[Number(s)] ?? null) : isObj(cur) ? (cur[String(s)] ?? null) : null;
  const last = path[path.length - 1] as Step;
  const old = Array.isArray(cur) ? cur[Number(last)] : isObj(cur) ? cur[String(last)] : null;
  const next = make(old ?? null);
  if (Array.isArray(cur)) cur[Number(last)] = next ?? null;
  else if (isObj(cur)) { if (next === undefined) delete cur[String(last)]; else cur[String(last)] = next; }
  return copy;
}

/** Strings of four characters or more in a body: what an error must never hold. */
export const leafStrings = (v: Json): string[] => nodes(v).flatMap((n) => (typeof n.value === 'string' && n.value.length >= 4 ? [n.value] : []));

export interface Variant {
  /** The node the variant changes (for an unknown key: the object that got the key). */
  readonly path: Step[];
  readonly at: string;
  readonly body: Json;
  /** The replacement, for a type flip. */
  readonly flip?: Json;
}

/** Each object field removed in turn. */
export function removedVariants(body: Json): Variant[] {
  return nodes(body).filter((n) => typeof n.path[n.path.length - 1] === 'string').map((n) => ({ path: n.path, at: fmt(n.path), body: replaceAt(body, n.path, () => undefined) }));
}

/** An unknown key added at each object level: the top level, every nested object, every object in an array. */
export function unknownKeyVariants(body: Json): Variant[] {
  return nodes(body).filter((n) => isObj(n.value)).map((n) => ({
    path: n.path,
    at: fmt(n.path),
    body: n.path.length === 0 && isObj(n.value) ? { ...n.value, [EXTRA_KEY]: 'surprise-value' } : replaceAt(body, n.path, (o) => (isObj(o) ? { ...o, [EXTRA_KEY]: 'surprise-value' } : o)),
  }));
}

/**
 * Each node's type flipped: a string to a number and null, a number to its text and null, a boolean to its text, 0 and null,
 * null to a number and a boolean, an object or array to null and a string; and, where `closedAt` says the node is an enum or a
 * literal, one more flip (a value outside the set / the constant changed). `closedAt` only chooses WHICH flips to try; it never
 * decides a verdict.
 */
export function flipVariants(body: Json, closedAt: (path: readonly Step[]) => 'enum' | 'literal' | null = () => null): Variant[] {
  const out: Variant[] = [];
  for (const node of nodes(body)) {
    const v = node.value;
    const flips: Json[] = typeof v === 'string' ? [7, null] : typeof v === 'number' ? [`${v}`, null] : typeof v === 'boolean' ? [`${v}`, 0, null] : v === null ? [7, true] : [null, 'x'];
    const closed = closedAt(node.path);
    if (closed === 'enum') flips.push('not-a-member-of-the-set');
    if (closed === 'literal') flips.push(typeof v === 'string' ? `${v}-changed` : typeof v === 'number' ? v + 1 : typeof v === 'boolean' ? !v : 'x');
    for (const flip of flips) out.push({ path: node.path, at: fmt(node.path), body: replaceAt(body, node.path, () => flip), flip });
  }
  return out;
}

/**
 * The verdict on one bad variant, shared by the replay (a schema) and the endpoint test (a function): the answer must be a
 * `schema` error with exactly ONE issue, at `path` with `code`, and nothing of the response body in the error. `null` when
 * so, else a line saying what was wrong.
 */
export function schemaErrorProblem(res: { ok: true } | { ok: false; error: ApiError }, path: string, code: string, label: string, body: Json): string | null {
  if (res.ok) return `${label}: accepted (if the schema declares this node nullable, list its path in \`nullable\` of its TARGETS rows and ENDPOINTS rows, README "Adding an endpoint", step 3; otherwise the schema is looser than the fixture says)`;
  const e = res.error;
  if (e.kind !== 'schema') return `${label}: got kind ${e.kind}`;
  const got = JSON.stringify(e.issues);
  if (got !== JSON.stringify([{ path, code }])) return `${label}: issues ${got}, wanted ${path} ${code}`;
  const text = JSON.stringify(e);
  const leaked = leafStrings(body).find((x) => text.includes(x));
  return leaked === undefined ? null : `${label}: the error holds a response value`;
}
