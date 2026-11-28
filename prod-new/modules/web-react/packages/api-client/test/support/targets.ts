import { z } from 'zod';
import { AccountPageSchema, AccountSchema } from '../../src/index.ts';
import { StatementSchema } from '../../src/schemas/index.ts';
import { loadFixture } from '../helpers.ts';
import type { Fixture, Json } from '../helpers.ts';
import { gram, nodes } from './variants.ts';

// The TARGETS table, shared by test/replay.test.ts (what a SCHEMA does with each fixture) and test/endpoints.test.ts (a row of
// ENDPOINTS must name a schema of this table and a fixture of that schema). Not a test file.

export interface Target { readonly fixture: string; readonly schema: z.ZodType; readonly nullable: readonly string[]; readonly inline?: Fixture }

/** One line per good fixture. A schema may have several (a GET, a POST recorded as a 201, a first page and a last page). */
export const TARGETS: readonly Target[] = [
  { fixture: 'account-get.200.json', schema: AccountSchema, nullable: [] },
  { fixture: 'account-create.201.json', schema: AccountSchema, nullable: [] },
  { fixture: 'account-rename.200.json', schema: AccountSchema, nullable: [] },
  { fixture: 'accounts-list.200.json', schema: AccountPageSchema, nullable: ['$.page.nextCursor'] },
  { fixture: 'accounts-list-last.200.json', schema: AccountPageSchema, nullable: ['$.page.nextCursor'] },
  { fixture: 'statement-get.200.json', schema: StatementSchema, nullable: ['$.billing'] },
  { fixture: 'statement-empty.200.json', schema: StatementSchema, nullable: ['$.billing'] },
];

export const fixtureOfTarget = (t: Target): Fixture => t.inline ?? loadFixture(t.fixture);
const bodyOfTarget = (t: Target): Json => {
  const b = fixtureOfTarget(t).body;
  if (b === undefined) throw new Error(`${t.fixture} has no body`);
  return b;
};

/** The paths a schema declares, read from the schema value itself, in the path grammar (`$.lines[].qty`): an independent view of what the fixtures must show. */
export function schemaPaths(schema: z.ZodType, prefix = '$'): string[] {
  return schemaNodes(schema, prefix).map((n) => n.path);
}
/** The same, each with what a generator may do at it: an object field can be removed, an object can get an unknown key. */
export function schemaNodes(schema: z.ZodType, prefix = '$', isField = false): { path: string; object: boolean; field: boolean }[] {
  if (schema instanceof z.ZodNullable) return schemaNodes(schema.unwrap() as z.ZodType, prefix, isField);
  if (schema instanceof z.ZodArray) return [{ path: prefix, object: false, field: isField }, ...schemaNodes(schema.element as z.ZodType, `${prefix}[]`)];
  if (schema instanceof z.ZodObject) return [{ path: prefix, object: true, field: isField }, ...Object.entries(schema.shape as Record<string, z.ZodType>).flatMap(([k, s]) => schemaNodes(s, `${prefix}.${k}`, true))];
  return [{ path: prefix, object: false, field: isField }];
}

/**
 * What the fixtures of ONE schema must show TOGETHER (the union over all of them, not each alone: a fixture may hold an empty
 * array or a null object, as long as another shows what it hides): every schema path is shown by some fixture, every array path
 * holds at least one element in some fixture, and every nullable path is a null in one fixture and a value in another.
 * `[]` when so. The README, "Adding an endpoint", step 4 and 5, says the same.
 */
export function showsProblems(schema: z.ZodType, targets: readonly Target[]): string[] {
  const own = targets.filter((t) => t.schema === schema);
  const out: string[] = [];
  if (own.length === 0) return ['no target has this schema'];
  const all = own.flatMap((t) => nodes(bodyOfTarget(t)).map((n) => ({ gram: gram(n.path), value: n.value })));
  const shown = new Set(all.map((n) => n.gram));
  for (const p of schemaPaths(schema)) if (!shown.has(p)) out.push(`${p}: a schema path that no fixture shows (record one that has it: an object present, an array with an element)`);
  for (const g of new Set(all.filter((n) => Array.isArray(n.value)).map((n) => n.gram))) {
    if (!all.some((n) => n.gram === g && Array.isArray(n.value) && n.value.length > 0)) out.push(`${g}: an array that no fixture shows with an element`);
  }
  for (const g of new Set(own.flatMap((t) => t.nullable))) {
    const at = all.filter((n) => n.gram === g);
    if (!at.some((n) => n.value === null)) out.push(`${g}: nullable, and no fixture shows it null`);
    if (!at.some((n) => n.value !== null)) out.push(`${g}: nullable, and no fixture shows it with a value (README, "Adding an endpoint", step 3)`);
  }
  return out;
}
