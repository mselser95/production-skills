import type { z } from 'zod';
import { AccountPageSchema, AccountSchema } from '../../src/index.ts';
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
];

export const fixtureOfTarget = (t: Target): Fixture => t.inline ?? loadFixture(t.fixture);
const bodyOfTarget = (t: Target): Json => {
  const b = fixtureOfTarget(t).body;
  if (b === undefined) throw new Error(`${t.fixture} has no body`);
  return b;
};

/**
 * What the fixtures of ONE schema must show TOGETHER, so that the replay (and every endpoint row that names the schema) proves
 * the whole schema: every array path holds at least one element in some fixture, and every nullable path is a null in one
 * fixture and a value in another. `[]` when so. (Every schema path being shown is checked per fixture in test/replay.test.ts.)
 */
export function showsProblems(schema: z.ZodType, targets: readonly Target[]): string[] {
  const own = targets.filter((t) => t.schema === schema);
  const out: string[] = [];
  if (own.length === 0) return ['no target has this schema'];
  const all = own.flatMap((t) => nodes(bodyOfTarget(t)).map((n) => ({ gram: gram(n.path), value: n.value })));
  for (const g of new Set(all.filter((n) => Array.isArray(n.value)).map((n) => n.gram))) {
    if (!all.some((n) => n.gram === g && Array.isArray(n.value) && n.value.length > 0)) out.push(`${g}: an array that no fixture shows with an element`);
  }
  for (const g of new Set(own.flatMap((t) => t.nullable))) {
    const at = all.filter((n) => n.gram === g);
    if (!at.some((n) => n.value === null)) out.push(`${g}: nullable, and no fixture shows it null`);
    if (!at.some((n) => n.value !== null)) out.push(`${g}: nullable, and no fixture shows it with a value`);
  }
  return out;
}
