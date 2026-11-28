// provenance: candidate; ttl: 2027-06-30; subject: every schema the package exports is strict at every level and holds no catch, default, transform, pipe, optional or nullable beyond an explicit (path, reason) list, whatever the source spelling
import { describe, expect, it } from 'vitest';
import { z } from 'zod';
import * as pkg from '../src/index.ts';
import * as schemas from '../src/schemas/index.ts';
import { WALKED_ZOD_VERSION, relaxations } from './schema-walk.ts';
import type { Allowed } from './schema-walk.ts';

// The exceptions, each with its reason. A new one is a change HERE, visible in review.
const ALLOWED: readonly Allowed[] = [
  { path: '$.page.nextCursor', kind: 'nullable', reason: 'the last page has no cursor: the one nullable field of the envelope' },
];

const isSchema = (v: object): v is z.ZodType => '_zod' in v;
function exported(): Map<string, z.ZodType> {
  const out = new Map<string, z.ZodType>();
  for (const mod of [pkg, schemas]) for (const [name, value] of Object.entries(mod)) if (typeof value === 'object' && value !== null && isSchema(value)) out.set(name, value);
  out.set('pageOf(AccountSchema)', schemas.pageOf(schemas.AccountSchema));
  return out;
}

describe('runtime walk: the exported schemas are strict and unrelaxed', () => {
  it('the walk is written for this zod version (control: re-read the walk when it moves)', () => {
    expect(z.core.version).toEqual(WALKED_ZOD_VERSION);
  });
  it('the walk finds the schemas the package exports (control: it is not walking nothing)', () => {
    expect([...exported().keys()].sort()).toEqual(['AccountPageSchema', 'AccountSchema', 'CurrencyCode', 'DecimalString', 'IsoTimestamp', 'pageOf(AccountSchema)']);
  });
  it('every exported schema: no relaxation outside the allow-list', () => {
    for (const [name, schema] of exported()) expect(relaxations(schema, ALLOWED), name).toEqual([]);
  });
  it('the allow-list is used: the one nullable is in the page schema, and nowhere else', () => {
    expect(relaxations(schemas.AccountPageSchema, [])).toEqual(["$.page.nextCursor: a 'nullable' node (not on the allow-list for this path)"]);
    expect(relaxations(schemas.AccountSchema, ALLOWED)).toEqual([]);
  });
  it('a relaxed schema fails the walk (control: green on the shipped one, RED on each relaxation)', () => {
    const { AccountSchema, DecimalString } = schemas;
    expect(relaxations(AccountSchema, ALLOWED)).toEqual([]);
    const relaxed: Record<string, z.ZodType> = {
      catch: DecimalString.catch('0'),
      'catch inside an object': z.strictObject({ amount: DecimalString.catch('0') }),
      loose: AccountSchema.loose(),
      'loose nested': z.strictObject({ inner: z.looseObject({ a: z.string() }) }),
      'plain z.object': z.object({ a: z.string() }),
      partial: AccountSchema.partial(),
      default: DecimalString.default('0'),
      optional: DecimalString.optional(),
      'optional key': z.strictObject({ a: z.string().optional() }),
      nullish: DecimalString.nullish(),
      transform: DecimalString.transform((v) => v),
      pipe: DecimalString.pipe(z.string()),
      overwrite: z.string().overwrite((v) => v.trim()),
      coerce: z.coerce.number(),
      union: z.union([z.string(), z.int()]),
      any: z.any(),
      'nullable off the list': z.strictObject({ a: z.string().nullable() }),
      'array of loose': z.array(AccountSchema.loose()),
      'extend': AccountSchema.extend({ ssn: z.string() }).loose(),
    };
    for (const [name, schema] of Object.entries(relaxed)) expect(relaxations(schema, ALLOWED), name).not.toEqual([]);
  });
});
