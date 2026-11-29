// provenance: candidate; ttl: 2027-06-30; subject: every export of every file under src/schemas/ (found by reading the directory) is strict at every level and holds no catch, default, transform, pipe, optional or nullable beyond an explicit (path, reason) list, whatever the source spelling
import { mkdirSync, mkdtempSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { describe, expect, it } from 'vitest';
import { z } from 'zod';
import * as account from '../src/schemas/account.ts';
import * as page from '../src/schemas/page.ts';
import { LEAF_KINDS, WALKED_ZOD_VERSION, listSchemaFiles, relaxations, staleAllowed, walkModules } from './schema-walk.ts';
import type { Allowed, SchemaModule } from './schema-walk.ts';

// THE ONE LIST A MAINTAINER EDITS: the nullable fields, each with its path and its reason. A schema in a new file under
// src/schemas/ needs NO other edit here: the walk reads the directory. A nullable that is not listed fails the walk and
// the failure prints the entry to add. The path is `$` (the root), `.key` (an object member), `[]` (an array element).
const ALLOWED: readonly Allowed[] = [
  { path: '$.page.nextCursor', kind: 'nullable', reason: 'the last page has no cursor: the one nullable field of the envelope' },
  { path: '$.billing', kind: 'nullable', reason: 'a statement nobody is billed for carries billing: null (the nullable nested object of StatementSchema)' },
];

const DIR = fileURLToPath(new URL('../src/schemas/', import.meta.url));
const FILES = listSchemaFiles(DIR);
const MODULES: SchemaModule[] = await Promise.all(FILES.map(async (file) => ({ file, exports: (await import(/* @vite-ignore */ pathToFileURL(join(DIR, file)).href)) as Record<string, unknown> })));

// The controls below build their relaxed variants from schemas of THEIR OWN, never from a shipped one: a refinement added
// to a shipped schema (a no-op superRefine, say) would otherwise break `.partial()` / `.extend()` here and an unrelated
// control would go red. The shipped schemas are only walked, never rebuilt.
const DEC = z.string().max(128).regex(/^-?(0|[1-9][0-9]*)(\.[0-9]+)?$/);
const CUR = z.string().regex(/^[A-Z]{3}$/);
const LOCAL = z.strictObject({ id: z.int().positive(), name: z.string().min(1), amount: DEC, inner: z.strictObject({ currency: CUR }) });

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
  it('a nullable inside an array of objects is listed as `$.items[].note` (`[]` is every element; `$.items[0].note` matches nothing), the grammar the replay lists use too', () => {
    const notes = z.strictObject({ items: z.array(z.strictObject({ id: z.int().positive(), note: z.string().min(1).nullable() })) });
    const entry = (path: string): Allowed => ({ path, kind: 'nullable', reason: 'a note is optional in the ledger' });
    expect(relaxations(notes, [entry('$.items[].note')]), 'control: the [] path is accepted').toEqual([]);
    expect(relaxations(notes, [entry('$.items[0].note')]).join('\n'), 'an index is not the grammar').toContain("'nullable' node");
    expect(relaxations(notes, []).join('\n')).toContain('$.items[].note');
  });
  it('a relaxed schema fails the walk (control: green on the shipped one, RED on each relaxation)', () => {
    expect(relaxations(account.AccountSchema, ALLOWED)).toEqual([]);
    expect(relaxations(LOCAL, ALLOWED), 'control: the local base is clean').toEqual([]);
    const relaxed: Record<string, z.ZodType> = {
      catch: DEC.catch('0'),
      'catch inside an object': z.strictObject({ amount: DEC.catch('0') }),
      loose: LOCAL.loose(),
      'loose nested': z.strictObject({ inner: z.looseObject({ a: z.string() }) }),
      'plain z.object': z.object({ a: z.string() }),
      partial: LOCAL.partial(),
      default: DEC.default('0'),
      optional: DEC.optional(),
      'optional key': z.strictObject({ a: z.string().optional() }),
      nullish: DEC.nullish(),
      transform: DEC.transform((v) => v),
      pipe: DEC.pipe(z.string()),
      overwrite: z.string().overwrite((v) => v.trim()),
      lowercase: CUR.toLowerCase(),
      coerce: z.coerce.number(),
      'coerce boolean': z.coerce.boolean(),
      'literal null': z.literal(null),
      'literal undefined': z.literal(undefined),
      'literal of a bigint': z.literal(1n),
      'enum of numbers': z.enum({ a: 1, b: 2 }),
      optional2: z.optional(z.string()),
      record: z.record(z.string(), z.string()),
      date: z.date(),
      bigint: z.bigint(),
      unknown: z.unknown(),
      union: z.union([z.string(), z.int()]),
      any: z.any(),
      'nullable off the list': z.strictObject({ a: z.string().nullable() }),
      'array of loose': z.array(LOCAL.loose()),
      'extend': LOCAL.extend({ ssn: z.string() }).loose(),
    };
    for (const [name, schema] of Object.entries(relaxed)) expect(relaxations(schema, ALLOWED), name).not.toEqual([]);
  });
  it('a NEW schema file is walked whether or not an index re-exports it: a loose one is a problem, a strict one is not (no list edited)', () => {
    const loose: SchemaModule = { file: 'tx.ts', exports: { TxSchema: LOCAL.loose() } };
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
    expect(one({ list: [LOCAL.loose()] })).toHaveLength(1);
    expect(one({ helper: () => LOCAL.loose() })).toHaveLength(1);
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
  it('a stale ALLOWED entry (a path that matches no nullable node of any walked schema) is a failure that names the entry', () => {
    expect(staleAllowed(MODULES, ALLOWED), 'the shipped list has no stale entry').toEqual([]);
    const withStale: readonly Allowed[] = [...ALLOWED, { path: '$.renamedField', kind: 'nullable', reason: 'the field was renamed and this line was forgotten' }];
    const stale = staleAllowed(MODULES, withStale);
    expect(stale).toHaveLength(1);
    expect(stale[0]).toContain("'$.renamedField'");
    expect(stale[0]).toContain('stale ALLOWED entry');
    // an entry for a path that exists but is not nullable there is stale too
    expect(staleAllowed(MODULES, [...ALLOWED, { path: '$.id', kind: 'nullable', reason: 'a mistaken entry on a field that is not nullable' }])).toHaveLength(1);
  });
  it('every walked ALLOWED path of the shipped list is reported as used by the walk (control for the stale check)', () => {
    expect(walkModules(MODULES, ALLOWED).used).toEqual(ALLOWED.map((a) => a.path).sort());
  });
});

describe('runtime walk: boolean, literal and enum are STRICT leaves; the kinds that stay refused say so', () => {
  const FLAGS = z.strictObject({ active: z.boolean(), status: z.enum(['open', 'closed']), kind: z.literal('invoice'), version: z.literal(2), draft: z.literal(false) });
  it('the leaf kinds are exactly the ones the README lists (the second of the two lists a new kind is added to)', () => {
    expect([...LEAF_KINDS]).toEqual(['string', 'number', 'boolean', 'literal', 'enum']);
  });
  it('control: a schema made of the strict leaves is clean, and each leaf alone is clean', () => {
    expect(relaxations(FLAGS, [])).toEqual([]);
    for (const leaf of [z.boolean(), z.enum(['a']), z.literal('x'), z.literal(1), z.literal(true), z.literal(['a', 'b'])]) expect(relaxations(z.strictObject({ f: leaf }), [])).toEqual([]);
  });
  it('a coercing boolean, a literal that is not a primitive and an enum that is not made of strings are each a problem; the refused kinds name themselves', () => {
    expect(relaxations(z.strictObject({ f: z.coerce.boolean() }), []).join('\n')).toContain('coercing boolean');
    expect(relaxations(z.strictObject({ f: z.literal(null) }), []).join('\n')).toContain('a literal whose value is not a string, a number or a boolean');
    expect(relaxations(z.strictObject({ f: z.literal(undefined) }), []).join('\n')).toContain('a literal whose value');
    expect(relaxations(z.strictObject({ f: z.enum({ a: 1 }) }), []).join('\n')).toContain('an enum with a member that is not a string');
    for (const [kind, schema] of [['union', z.union([z.string(), z.int()])], ['optional', z.optional(z.string())], ['record', z.record(z.string(), z.string())], ['any', z.any()], ['unknown', z.unknown()], ['date', z.date()], ['bigint', z.bigint()]] as const) {
      const lines = relaxations(z.strictObject({ f: schema }), []);
      expect(lines, kind).toHaveLength(1);
      expect(lines[0], kind).toContain(`a '${kind}' node is refused:`);
      expect(lines[0], kind).toContain('README');
    }
  });
  it('the zod schemas themselves refuse what a flag, a status and a constant must refuse (no coercion)', () => {
    const ok = { active: true, status: 'open', kind: 'invoice', version: 2, draft: false };
    expect(FLAGS.safeParse(ok).success).toBe(true);
    for (const bad of [{ ...ok, active: 'true' }, { ...ok, active: 1 }, { ...ok, active: null }, { ...ok, status: 'archived' }, { ...ok, status: 0 }, { ...ok, kind: 'quote' }, { ...ok, version: '2' }, { ...ok, version: 3 }, { ...ok, draft: true }, { ...ok, draft: 'false' }]) expect(FLAGS.safeParse(bad).success, JSON.stringify(bad)).toBe(false);
  });
});

describe('an optional key is refused, and the walk says what to do instead', () => {
  it('a schema with an optional (or nullish) field is a relaxation naming "always send the key, null when empty ... nullable"', () => {
    const optional = z.strictObject({ id: z.int(), memo: z.string().optional() });
    const lines = relaxations(optional, ALLOWED);
    expect(lines).toHaveLength(1);
    expect(lines[0]).toContain('$.memo');
    expect(lines[0]).toContain('always send the key, null when empty');
    expect(relaxations(z.strictObject({ memo: z.string().nullish() }), ALLOWED).join()).toContain('always send the key, null when empty');
  });
});
