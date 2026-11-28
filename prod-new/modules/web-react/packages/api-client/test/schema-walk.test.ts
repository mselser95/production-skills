// provenance: candidate; ttl: 2027-06-30; subject: every export of every file under src/schemas/ (found by reading the directory) is strict at every level and holds no catch, default, transform, pipe, optional or nullable beyond an explicit (path, reason) list, whatever the source spelling
import { mkdirSync, mkdtempSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { describe, expect, it } from 'vitest';
import { z } from 'zod';
import * as account from '../src/schemas/account.ts';
import * as page from '../src/schemas/page.ts';
import { WALKED_ZOD_VERSION, listSchemaFiles, relaxations, walkModules } from './schema-walk.ts';
import type { Allowed, SchemaModule } from './schema-walk.ts';

// THE ONE LIST A MAINTAINER EDITS: the nullable fields, each with its path and its reason. A schema in a new file under
// src/schemas/ needs NO other edit here: the walk reads the directory. A nullable that is not listed fails the walk and
// the failure prints the entry to add. The path is `$` (the root), `.key` (an object member), `[]` (an array element).
const ALLOWED: readonly Allowed[] = [
  { path: '$.page.nextCursor', kind: 'nullable', reason: 'the last page has no cursor: the one nullable field of the envelope' },
];

const DIR = fileURLToPath(new URL('../src/schemas/', import.meta.url));
const FILES = listSchemaFiles(DIR);
const MODULES: SchemaModule[] = await Promise.all(FILES.map(async (file) => ({ file, exports: (await import(/* @vite-ignore */ pathToFileURL(join(DIR, file)).href)) as Record<string, unknown> })));

describe('runtime walk: everything under src/schemas/ is strict and unrelaxed', () => {
  it('the walk is written for this zod version (control: re-read the walk when it moves)', () => {
    expect(z.core.version).toEqual(WALKED_ZOD_VERSION);
  });
  it('discovery reads the directory: it finds every .ts file at any depth (an independent listing agrees), and the shipped schemas are among the walked ones', () => {
    const independent = readdirSync(DIR, { recursive: true, encoding: 'utf8' }).filter((n) => n.endsWith('.ts')).map((n) => n.split('\\').join('/')).sort();
    expect(FILES).toEqual(independent);
    expect(FILES).toEqual(expect.arrayContaining(['account.ts', 'page.ts', 'index.ts']));
    const walked = walkModules(MODULES, ALLOWED).walked;
    for (const want of ['account.ts#AccountSchema', 'account.ts#DecimalString', 'account.ts#CurrencyCode', 'account.ts#IsoTimestamp', 'page.ts#AccountPageSchema', 'page.ts#FACTORY_EXAMPLES[pageOf(example)]']) expect(walked, want).toContain(want);
  });
  it('listSchemaFiles lists a nested file that no index re-exports (control for the directory read)', () => {
    const d = mkdtempSync(join(tmpdir(), 'api-client-walk-'));
    try {
      mkdirSync(join(d, 'deep/er'), { recursive: true });
      writeFileSync(join(d, 'index.ts'), '');
      writeFileSync(join(d, 'tx.ts'), '');
      writeFileSync(join(d, 'deep/er/z.ts'), '');
      writeFileSync(join(d, 'notes.md'), '');
      expect(listSchemaFiles(d)).toEqual(['deep/er/z.ts', 'index.ts', 'tx.ts']);
    } finally {
      rmSync(d, { recursive: true, force: true });
    }
  });
  it('every export of every schema file: no problem outside the allow-list', () => {
    expect(walkModules(MODULES, ALLOWED).problems).toEqual([]);
  });
  it('the allow-list is used: the one nullable is in the page schema, the failure names the entry to add, and nothing else is nullable', () => {
    expect(relaxations(page.AccountPageSchema, [])).toEqual(["$.page.nextCursor: a 'nullable' node (not on the allow-list for this path)"]);
    expect(relaxations(account.AccountSchema, ALLOWED)).toEqual([]);
    const { problems } = walkModules(MODULES, []);
    expect(problems.length).toBeGreaterThan(0);
    expect(problems.some((p) => p.includes("path: '$.page.nextCursor'"))).toBe(true);
    expect(problems.every((p) => p.includes('ALLOWED in test/schema-walk.test.ts'))).toBe(true);
  });
  it('a relaxed schema fails the walk (control: green on the shipped one, RED on each relaxation)', () => {
    const { AccountSchema, DecimalString } = account;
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
      lowercase: account.CurrencyCode.toLowerCase(),
      coerce: z.coerce.number(),
      union: z.union([z.string(), z.int()]),
      any: z.any(),
      'nullable off the list': z.strictObject({ a: z.string().nullable() }),
      'array of loose': z.array(AccountSchema.loose()),
      'extend': AccountSchema.extend({ ssn: z.string() }).loose(),
    };
    for (const [name, schema] of Object.entries(relaxed)) expect(relaxations(schema, ALLOWED), name).not.toEqual([]);
  });
  it('a NEW schema file is walked whether or not an index re-exports it: a loose one is a problem, a strict one is not (no list edited)', () => {
    const loose: SchemaModule = { file: 'tx.ts', exports: { TxSchema: account.AccountSchema.loose() } };
    const plain: SchemaModule = { file: 'tx.ts', exports: { TxSchema: z.strictObject({ id: z.int().positive() }) } };
    expect(walkModules([...MODULES, loose], ALLOWED).problems.map((p) => p.split(' ')[0])).toEqual(['tx.ts#TxSchema']);
    expect(walkModules([...MODULES, plain], ALLOWED).problems).toEqual([]);
    expect(walkModules([...MODULES, plain], ALLOWED).walked).toContain('tx.ts#TxSchema');
    const withNullable = (allowed: readonly Allowed[]): string[] => walkModules([{ file: 'tx.ts', exports: { TxSchema: z.strictObject({ unlistedField: z.string().nullable() }) } }], allowed).problems;
    expect(withNullable(ALLOWED).join('\n')).toContain("add { path: '$.unlistedField', kind: 'nullable'");
    expect(withNullable([...ALLOWED, { path: '$.unlistedField', kind: 'nullable', reason: 'the field is optional in the ledger' }])).toEqual([]);
  });
  it('an export that is neither a schema, a declared factory nor a constant is a problem (nothing escapes by its shape)', () => {
    const one = (exports: Record<string, unknown>): string[] => walkModules([...MODULES, { file: 'tx.ts', exports }], ALLOWED).problems;
    expect(one({ config: { a: 1 } })).toHaveLength(1);
    expect(one({ list: [account.AccountSchema.loose()] })).toHaveLength(1);
    expect(one({ helper: () => account.AccountSchema.loose() })).toHaveLength(1);
    expect(one({ helper: function wrap(s: z.ZodType) { return s; } })[0]).toContain('not a declared factory');
    expect(one({ Cls: class X {} })).toHaveLength(1);
    expect(one({ nothing: null })).toHaveLength(1);
    expect(one({ N: 5, S: 'x', B: true, R: /x/ })).toEqual([]);
  });
  it('a declared factory is applied to its example and the result is walked; a malformed declaration is a problem', () => {
    const make = (item: z.ZodType): z.ZodType => z.strictObject({ items: z.array(item) });
    const loosen = (item: z.ZodType): z.ZodType => z.looseObject({ items: z.array(item) });
    const one = (exports: Record<string, unknown>): string[] => walkModules([...MODULES, { file: 'tx.ts', exports }], ALLOWED).problems;
    expect(one({ make, FACTORY_EXAMPLES: [{ factory: make, example: account.AccountSchema }] })).toEqual([]);
    expect(one({ loosen, FACTORY_EXAMPLES: [{ factory: loosen, example: account.AccountSchema }] })).toHaveLength(1);
    expect(one({ make, FACTORY_EXAMPLES: [{ factory: make }] })[0]).toContain('FACTORY_EXAMPLES');
    expect(one({ FACTORY_EXAMPLES: { factory: make } })[0]).toContain('array');
  });
});
