// provenance: candidate; ttl: 2027-06-30; subject: recorded service responses replayed through the schemas, with generated bad variants that each yield the right typed error at the right path
import { readdirSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { z } from 'zod';
import { AccountPageSchema, AccountSchema, parseNoContent, parseResponse } from '../src/index.ts';
import type { ApiError } from '../src/index.ts';
import * as barrel from '../src/schemas/index.ts';
import { FIXTURE_DIR, loadFixture, responseOf } from './helpers.ts';
import type { Fixture, Json } from './helpers.ts';
import type { SchemaModule } from './schema-walk.ts';
import { FACTORY_EXPORT, closedValues, isFactoryExample, isSchema, kindAt, loadSchemaModules, schemaAt, signature } from './schema-walk.ts';
import { TARGETS, schemaNodes, schemaPaths, showsProblems } from './support/targets.ts';
import type { Target } from './support/targets.ts';
import { flipVariants, fmt, gram, isObj, nodes, removedVariants, replaceAt, schemaErrorProblem, unknownKeyVariants } from './support/variants.ts';

// To add an endpoint: put its good fixture in fixtures/ and one row in TARGETS (test/support/targets.ts). Every bad variant below is GENERATED from
// the fixture's body, so a new field is covered the moment the fixture shows it; a schema field that no fixture
// shows fails 'every schema path is shown by a fixture'.
const ERROR_FIXTURES = ['account-get.404.json', 'account-get.502.json'];
// Endpoints declared `expect: 'no-content'`: the good ones (an empty 204, an empty 205; any number of them) and the two that
// are NOT no-content.
const NO_CONTENT_GOOD: readonly string[] = ['account-delete.204.json', 'account-delete.205.json'];
const NO_CONTENT_BAD = ['account-delete.204-body.json', 'account-delete.200-body.json'];

// A target of THIS file, not a shipped fixture: a resource with a boolean, an enum and two literals, so the generators below
// are proven on those leaf kinds here, whatever the shipped schemas hold. (The live selftest walks the README steps with a
// boolean and an enum on a new resource as well.)
const FLAGS_SCHEMA = z.strictObject({ id: z.int().positive(), active: z.boolean(), status: z.enum(['open', 'closed']), kind: z.literal('invoice'), version: z.literal(2), paid: z.literal(false) });
const FLAGS_TARGET: Target = {
  fixture: '(inline: a resource with a boolean, an enum and literals)',
  schema: FLAGS_SCHEMA,
  nullable: [],
  inline: { description: 'inline', request: { method: 'GET', path: '/flags/1' }, status: 200, headers: { 'content-type': 'application/json', 'x-request-id': 'req-aa11bb22cc33' }, body: { id: 1, active: true, status: 'open', kind: 'invoice', version: 2, paid: false } },
};
const fixtureOf = (t: Target): Fixture => t.inline ?? loadFixture(t.fixture);
// A nullable INSIDE an array of objects, in the path grammar of every list a maintainer edits (`[]` is EVERY element: the
// same `$.items[].note` ALLOWED uses in test/schema-walk.test.ts, never `$.items[0].note`), with one element whose note is null.
const NOTES_TARGET: Target = {
  fixture: '(inline: an array of objects with a nullable note)',
  schema: z.strictObject({ items: z.array(z.strictObject({ id: z.int().positive(), note: z.string().min(1).nullable() })) }),
  nullable: ['$.items[].note'],
  inline: { description: 'inline', request: { method: 'GET', path: '/notes' }, status: 200, headers: { 'content-type': 'application/json', 'x-request-id': 'req-aa11bb22cc33' }, body: { items: [{ id: 1, note: null }, { id: 2, note: 'second note' }] } },
};
const FLIP_TARGETS: readonly Target[] = [...TARGETS, FLAGS_TARGET, NOTES_TARGET];

// The number of variants each generator below must produce, computed HERE from the fixture's body (and three constants
// for the header and status variants), not from the generators' loops: a generator that skips a case fails its count,
// and a fixture added to TARGETS needs no count edited.
const STATUS_VARIANTS = 11;
const CUT_VARIANTS = 4;
const CONTENT_TYPE_VARIANTS = 4;
// A boolean has three flips ("true", 0, null), every other node two; an enum and a literal one more (a value outside the
// set / a changed constant). Written as a table here, not read from the generator.
const flipCount = (value: Json, kind: string): number => (typeof value === 'boolean' ? 3 : 2) + (kind === 'enum' || kind === 'literal' ? 1 : 0);
function expectedCounts(t: Target): { removed: number; flips: number; unknown: number; cross: number } {
  const all = nodes(fixtureBody(t));
  const body = fixtureBody(t);
  const page = isObj(body) ? body['page'] : undefined;
  const items = isObj(body) ? body['items'] : undefined;
  const paged = page !== undefined && isObj(page) && items !== undefined && Array.isArray(items) && items.length > 0;
  return {
    removed: all.filter((n) => typeof n.path[n.path.length - 1] === 'string').length,
    // two flips per node; a flip to null that the target lists as nullable is accepted, not counted
    flips: all.reduce((a, n) => a + flipCount(n.value, kindAt(schemaAt(t.schema, n.path))), 0) - all.filter((n) => n.value !== null && t.nullable.includes(gram(n.path))).length,
    unknown: all.filter((n) => isObj(n.value)).length,
    cross: !paged ? 0 : 1 + (items.length >= 2 ? 1 : 0) + (page['limit'] === items.length ? 1 : 0),
  };
}
const total = (pick: (c: ReturnType<typeof expectedCounts>) => number, list: readonly Target[] = TARGETS): number => list.reduce((a, t) => a + pick(expectedCounts(t)), 0);

async function run(t: Target, body: Json, over: { status?: number; headers?: Record<string, string> } = {}): Promise<{ ok: true } | { ok: false; error: ApiError }> {
  return runRaw(t, JSON.stringify(body), over);
}
async function runRaw(t: Target, text: string, over: { status?: number; headers?: Record<string, string> } = {}): Promise<{ ok: true } | { ok: false; error: ApiError }> {
  const f = fixtureOf(t);
  const r = await parseResponse(t.schema, responseOf(over.status ?? f.status, over.headers ?? f.headers, text), { endpoint: 'GET /replay' });
  return r.ok ? { ok: true } : { ok: false, error: r.error };
}
const expectSchemaError = schemaErrorProblem;
const fixtureBody = (t: Target): Json => {
  const b = fixtureOf(t).body;
  if (b === undefined) throw new Error('target fixture has no body');
  return b;
};

/**
 * The statuses the package treats as a SUCCESS WITH A BODY, read from `parseResponse` itself (there is no constant for the
 * set in src/parse.ts: it is the range test `status < 200 || status >= 300` and the 204 / 205 `empty` rule), by asking it
 * with a good body for every status a response can have. A good fixture may carry any of them (a POST recorded as a 201 is
 * as good as a GET recorded as a 200); the set is not re-typed here.
 */
async function successStatuses(t: Target): Promise<number[]> {
  const out: number[] = [];
  for (let status = 100; status < 600; status++) if ((await run(t, fixtureBody(t), { status })).ok) out.push(status);
  return out;
}

/** Every ...Schema export of the barrel with no target of that very schema, and every declared factory whose result has no target of its shape. */
function uncovered(barrelExports: Record<string, unknown>, modules: readonly SchemaModule[], targets: readonly Target[]): string[] {
  const missing: string[] = [];
  for (const [name, value] of Object.entries(barrelExports)) {
    if (isSchema(value) && !targets.some((t) => t.schema === value)) missing.push(`${name}: exported from src/schemas/index.ts and no row of TARGETS uses it`);
  }
  const shapes = new Set(targets.map((t) => signature(t.schema)));
  for (const m of modules) {
    const list = m.exports[FACTORY_EXPORT];
    if (!Array.isArray(list)) continue;
    for (const f of list) if (isFactoryExample(f) && !shapes.has(signature(f.factory(f.example)))) missing.push(`${m.file}#${f.factory.name}(example): a declared factory and no row of TARGETS has a schema of that shape`);
  }
  return missing;
}

/** The package never transforms: the value a schema returns for a good body equals the body, and the (frozen) body is untouched. `[]` when so. */
function transformProblems(schema: z.ZodType, body: Json): string[] {
  const freeze = (v: Json): Json => {
    if (typeof v === 'object' && v !== null) { Object.values(v).forEach(freeze); Object.freeze(v); }
    return v;
  };
  const pristine = structuredClone(body);
  const input = freeze(structuredClone(pristine));
  const r = schema.safeParse(input);
  if (!r.success) return ['the schema refused a good body'];
  const out: string[] = [];
  if (!isDeepEqual(r.data, pristine) || JSON.stringify(r.data) !== JSON.stringify(pristine)) out.push('the value returned differs from the input (a key, a value or the key order)');
  if (!isDeepEqual(input, pristine)) out.push('the schema wrote to its input');
  return out;
}
/** Strict structural equality by value, with the key order of objects compared too through JSON above. */
const isDeepEqual = (a: unknown, b: unknown): boolean => {
  try {
    expect(a).toStrictEqual(b);
    return true;
  } catch {
    return false;
  }
};

describe('replay: recorded good responses', () => {
  it('the success statuses are the 2xx ones that carry a body, found by asking the package (control for the next test)', async () => {
    const set = await successStatuses(TARGETS[0] as Target);
    expect(set).toContain(200);
    expect(set).toContain(201);
    expect(set.every((s) => s >= 200 && s < 300), 'only 2xx').toBe(true);
    expect(set).not.toContain(204);
    expect(set).not.toContain(205);
    expect(set).not.toContain(301);
    expect(set).not.toContain(404);
  });
  it('every good fixture parses, with its request id, and every target is a fixture file on disk', async () => {
    const success = await successStatuses(TARGETS[0] as Target);
    for (const t of TARGETS) {
      const f = loadFixture(t.fixture);
      expect(success, `${t.fixture}: a good fixture carries a status the package accepts with a body`).toContain(f.status);
      const r = await parseResponse(t.schema, responseOf(f.status, f.headers, JSON.stringify(f.body)), { endpoint: 'GET /replay' });
      expect(r.ok, t.fixture).toBe(true);
      expect(r.ok && JSON.stringify(r.value)).toBe(JSON.stringify(f.body));
    }
  });
  it('every fixture file is either a replay target or a known error fixture (a new file must be wired in)', () => {
    const files = readdirSync(FIXTURE_DIR).filter((n) => n.endsWith('.json')).sort();
    const listed = [...TARGETS.map((t) => t.fixture), ...ERROR_FIXTURES, ...NO_CONTENT_GOOD, ...NO_CONTENT_BAD];
    expect(files.filter((f) => !listed.includes(f)), 'a file in fixtures/ that no list names: add a row to TARGETS (test/support/targets.ts) for a good body, or list it in NO_CONTENT_GOOD / NO_CONTENT_BAD (no-content endpoints) or ERROR_FIXTURES at the top of test/replay.test.ts (README, "Adding an endpoint", steps 4, 5 and "A no-content endpoint")').toEqual([]);
    expect(listed.filter((f) => !files.includes(f)), 'a name in TARGETS / NO_CONTENT_GOOD / NO_CONTENT_BAD / ERROR_FIXTURES with no file in fixtures/ (README, step 4)').toEqual([]);
    expect(files).toEqual([...listed].sort());
  });
  it('every schema path is shown by SOME fixture of that schema (the union: a field added to a schema without a fixture fails here), and no fixture shows a path the schema lacks', () => {
    for (const schema of new Set(TARGETS.map((t) => t.schema))) {
      const own = TARGETS.filter((t) => t.schema === schema);
      const shown = new Set(own.flatMap((t) => nodes(fixtureBody(t)).map((n) => gram(n.path))));
      for (const p of schemaPaths(schema)) expect(shown.has(p), `${own.map((t) => t.fixture).join(' + ')}: schema path ${p} is not shown by any fixture of the schema (README, "Adding an endpoint", step 4)`).toBe(true);
      for (const t of own) {
        const declared = new Set(schemaPaths(schema));
        for (const p of new Set(nodes(fixtureBody(t)).map((n) => gram(n.path)))) expect(declared.has(p), `${t.fixture}: fixture path ${p} is not in the schema`).toBe(true);
      }
    }
  });
  it('the fixtures of each schema show it whole TOGETHER: every array with an element, every nullable path as null in one and as a value in another', () => {
    for (const schema of new Set(TARGETS.map((t) => t.schema))) expect(showsProblems(schema, TARGETS)).toEqual([]);
  });
  it('control: an array no fixture fills, and a nullable shown only as null or only as a value, are each named', () => {
    const arr = z.strictObject({ items: z.array(z.string()), note: z.string().nullable() });
    const mk = (note: string | null, items: string[], nullable: string[]): Target => ({ fixture: 'inline', schema: arr, nullable, inline: { description: 'inline', request: { method: 'GET', path: '/x' }, status: 200, headers: {}, body: { items, note } } });
    expect(showsProblems(arr, [mk('n', ['a'], ['$.note']), mk(null, [], ['$.note'])])).toEqual([]);
    expect(showsProblems(arr, [mk('n', [], ['$.note']), mk(null, [], ['$.note'])]).join()).toContain('$.items: an array that no fixture shows with an element');
    expect(showsProblems(arr, [mk('n', ['a'], ['$.note'])]).join()).toContain('no fixture shows it null');
    expect(showsProblems(arr, [mk(null, ['a'], ['$.note'])]).join()).toContain('no fixture shows it with a value');
    expect(showsProblems(arr, [])).toEqual(['no target has this schema']);
  });
  it('a nullable nested object and an array: fixtures {object present + non-empty array, object null + empty array} are green; drop the first and the paths no fixture shows are named', () => {
    const [present, empty] = ['statement-get.200.json', 'statement-empty.200.json'].map((n) => TARGETS.find((t) => t.fixture === n) as Target);
    const schema = (present as Target).schema;
    expect(showsProblems(schema, [present as Target, empty as Target])).toEqual([]);
    expect(isObj(fixtureBody(empty as Target)) && fixtureBody(empty as Target)).toMatchObject({ billing: null, lines: [] });
    const named = showsProblems(schema, [empty as Target]).join('\n');
    for (const p of ['$.billing.name', '$.lines[]', '$.lines[].sku', '$.lines[].qty']) expect(named, p).toContain(p);
    expect(named).toContain('no fixture shows it with a value');
    expect(showsProblems(schema, [present as Target]).join('\n')).toContain('no fixture shows it null');
  });
  it('every ...Schema the schemas barrel exports, and every declared factory applied to its example, has a good fixture in TARGETS', async () => {
    const missing = uncovered(barrel, await loadSchemaModules(fileURLToPath(new URL('../src/schemas/', import.meta.url))), TARGETS);
    expect(missing.map((m) => `${m}. Add a good fixture in fixtures/ and a row in TARGETS of test/support/targets.ts (README, "Adding an endpoint", steps 4 and 5)`)).toEqual([]);
  });
  it('control: an exported schema no target uses, and a factory whose result no target has, are both named as uncovered', async () => {
    const extra = z.strictObject({ id: z.int().positive() });
    const modules = [{ file: 'x.ts', exports: { [FACTORY_EXPORT]: [{ factory: function wrap(item: z.ZodType) { return z.strictObject({ items: z.array(item) }); }, example: z.string() }] } }];
    const missing = uncovered({ ExtraSchema: extra, AccountSchema, notASchema: 5 }, modules, TARGETS);
    expect(missing).toHaveLength(2);
    expect(missing[0]).toContain('ExtraSchema');
    expect(missing[1]).toContain('x.ts#wrap(example)');
    expect(uncovered({ AccountSchema }, [], TARGETS), 'a covered schema is not named').toEqual([]);
  });
  it('the schema never transforms: for each good body, deep-frozen first, the value returned equals the input exactly (same keys, same values, same order) and the input is untouched', () => {
    for (const t of FLIP_TARGETS) expect(transformProblems(t.schema, fixtureBody(t)).map((m) => `${t.fixture}: ${m}`)).toEqual([]);
  });
  it('control: a schema that rewrites a value on the way out (a refinement that writes, a transform) is named by that check', () => {
    const body = { name: 'ABC', inner: { code: 'USD' } };
    const base = z.strictObject({ name: z.string(), inner: z.strictObject({ code: z.string() }) });
    expect(transformProblems(base, body), 'control: the plain schema is clean').toEqual([]);
    const writes = base.refine((v) => { v.inner.code = v.inner.code.toLowerCase(); return true; });
    expect(transformProblems(writes, body).join('\n')).toContain('the value returned differs from the input');
    expect(transformProblems(base.transform((v) => ({ ...v, name: 'x' })), body).join('\n')).toContain('the value returned differs from the input');
    expect(transformProblems(z.strictObject({ name: z.string(), inner: z.strictObject({ code: z.string() }) }).refine((v) => { Reflect.set(v, 'extra', 1); return true; }), body).join('\n')).toContain('differs');
  });
});

/**
 * Every schema path must get its variants from at least one fixture that SHOWS it: the paths that produced a variant, over all
 * the fixtures of a schema, are exactly the paths the schema declares for that generator (a removed variant: every object
 * field; an unknown key: every object; a flip: every path). `[]` when so, else one line per schema naming what lost its variants.
 */
function coverageOfVariants(targets: readonly Target[], make: (body: Json) => { path: readonly (string | number)[] }[], want: (n: { path: string; object: boolean; field: boolean }) => boolean, what: string): string[] {
  const out: string[] = [];
  for (const schema of new Set(targets.map((t) => t.schema))) {
    const got = new Set(targets.filter((t) => t.schema === schema).flatMap((t) => make(fixtureBody(t)).map((v) => gram(v.path))));
    const expected = new Set(schemaNodes(schema).filter(want).map((n) => n.path));
    const lost = [...expected].filter((p) => !got.has(p));
    const extra = [...got].filter((p) => !expected.has(p));
    if (lost.length > 0 || extra.length > 0) out.push(`${what}: paths with no variants [${lost.join(', ')}]; variants at paths the schema lacks [${extra.join(', ')}]`);
  }
  return out;
}

describe('replay: generated bad variants', () => {
  it('control: variants for the nested paths come from the fixture that shows them; with only the fixture that hides them (billing null, lines empty) the lost paths are named', () => {
    const both = TARGETS.filter((t) => t.fixture.startsWith('statement-'));
    expect(both).toHaveLength(2);
    expect(coverageOfVariants(both, removedVariants, (x) => x.field, 'removed')).toEqual([]);
    expect(coverageOfVariants(both, unknownKeyVariants, (x) => x.object, 'unknown-key')).toEqual([]);
    const onlyEmpty = both.filter((t) => t.fixture === 'statement-empty.200.json');
    const lost = coverageOfVariants(onlyEmpty, removedVariants, (x) => x.field, 'removed').join('\n');
    for (const p of ['$.billing.name', '$.lines[].sku', '$.lines[].qty']) expect(lost, p).toContain(p);
    expect(coverageOfVariants(onlyEmpty, unknownKeyVariants, (x) => x.object, 'unknown-key').join('\n')).toContain('$.lines[]');
  });
  it('each field removed yields a schema error at exactly that path', async () => {
    let n = 0;
    for (const t of TARGETS) {
      const body = fixtureBody(t);
      for (const v of removedVariants(body)) {
        const label = `${t.fixture} remove ${v.at}`;
        const problem = expectSchemaError(await run(t, v.body), v.at, 'type', label, v.body);
        expect(problem, label).toBeNull();
        n++;
      }
    }
    expect(n, 'removed-field variants').toBe(total((c) => c.removed));
    expect(coverageOfVariants(TARGETS, removedVariants, (x) => x.field, 'removed')).toEqual([]);
  });
  it('each field type-flipped (string to number, number to string, anything to null, object to a string) yields the right error', async () => {
    let n = 0;
    for (const t of FLIP_TARGETS) {
      const body = fixtureBody(t);
      for (const v of flipVariants(body, (path) => closedValues(schemaAt(t.schema, path))?.kind ?? null)) {
        const label = `${t.fixture} flip ${v.at} -> ${JSON.stringify(v.flip)}`;
        const acceptedNull = v.flip === null && t.nullable.includes(gram(v.path));
        const res = await run(t, v.body);
        if (acceptedNull) { expect(res.ok, label).toBe(true); continue; }
        expect(expectSchemaError(res, v.at, 'type', label, v.body), label).toBeNull();
        n++;
      }
    }
    expect(n, 'type-flip variants').toBe(total((c) => c.flips, FLIP_TARGETS));
    expect(coverageOfVariants(FLIP_TARGETS, (b) => flipVariants(b), () => true, 'flip')).toEqual([]);
  });
  it('an unknown field added at each object level is a schema error at that object (unknown-key)', async () => {
    let n = 0;
    for (const t of TARGETS) {
      const body = fixtureBody(t);
      for (const v of unknownKeyVariants(body)) {
        const label = `${t.fixture} extra field at ${v.at}`;
        expect(expectSchemaError(await run(t, v.body), v.at, 'unknown-key', label, v.body), label).toBeNull();
        n++;
      }
    }
    expect(n, 'unknown-field variants').toBe(total((c) => c.unknown));
    expect(coverageOfVariants(TARGETS, unknownKeyVariants, (x) => x.object, 'unknown-key')).toEqual([]);
  });
  it('a truncated body is a body error (invalid-json), at several cut points', async () => {
    let n = 0;
    for (const t of TARGETS) {
      const text = JSON.stringify(fixtureBody(t));
      for (const cut of [1, Math.floor(text.length / 3), Math.floor(text.length / 2), text.length - 1]) {
        const res = await runRaw(t, text.slice(0, cut));
        expect(res.ok, `${t.fixture} cut ${cut}`).toBe(false);
        expect(!res.ok && res.error).toMatchObject({ kind: 'body', reason: 'invalid-json' });
        n++;
      }
    }
    expect(n, 'truncated variants').toBe(TARGETS.length * CUT_VARIANTS);
  });
  it('a wrong or missing content type is a body error (content-type)', async () => {
    let n = 0;
    for (const t of TARGETS) {
      const f = loadFixture(t.fixture);
      for (const ct of ['text/html', 'text/plain; charset=utf-8', 'application/xml', undefined]) {
        const headers: Record<string, string> = { ...f.headers };
        delete headers['content-type'];
        if (ct !== undefined) headers['content-type'] = ct;
        const res = await run(t, fixtureBody(t), { headers });
        expect(!res.ok && res.error, `${t.fixture} ${String(ct)}`).toMatchObject({ kind: 'body', reason: 'content-type', requestId: f.headers['x-request-id'] ?? null });
        n++;
      }
    }
    expect(n, 'content-type variants').toBe(TARGETS.length * CONTENT_TYPE_VARIANTS);
  });
  it('every non-2xx status over a good body is an http error carrying the request id', async () => {
    let n = 0;
    for (const t of TARGETS) {
      const f = loadFixture(t.fixture);
      for (const status of [301, 400, 401, 403, 404, 409, 422, 429, 500, 502, 503]) {
        const res = await run(t, fixtureBody(t), { status });
        expect(!res.ok && res.error, `${t.fixture} ${status}`).toEqual({ kind: 'http', endpoint: 'GET /replay', requestId: f.headers['x-request-id'] ?? null, status });
        n++;
      }
    }
    expect(n, 'status variants').toBe(TARGETS.length * STATUS_VARIANTS);
  });
  it('a page whose numbers disagree with its items is a schema error at the field that is wrong (generated from each page fixture)', async () => {
    let n = 0;
    for (const t of TARGETS) {
      const body = fixtureBody(t);
      const page = isObj(body) ? body['page'] : undefined;
      const items = isObj(body) ? body['items'] : undefined;
      if (page === undefined || !isObj(page) || items === undefined || !Array.isArray(items) || items.length === 0) continue;
      const cases: [string, Json, string][] = [
        ['total below the items', replaceAt(body, ['page', 'total'], () => items.length - 1), '$.page.total'],
        ['limit below the items', replaceAt(body, ['page', 'limit'], () => items.length - 1), '$.page.limit'],
        ['one more item than the limit', replaceAt(replaceAt(body, ['items', items.length], () => items[0] ?? null), ['page', 'total'], () => 1000), '$.page.limit'],
      ];
      for (const [what, variant, path] of cases) {
        if (what === 'one more item than the limit' && page['limit'] !== items.length) continue; // only a full page can overflow by one
        if (what === 'limit below the items' && items.length < 2) continue; // a limit of 0 is a different error (not positive)
        const label = `${t.fixture} ${what}`;
        expect(expectSchemaError(await run(t, variant), path, 'other', label, variant), label).toBeNull();
        n++;
      }
    }
    expect(n, 'cross-field variants').toBe(total((c) => c.cross));
  });
});

describe('replay: recorded error responses', () => {
  it('each error fixture is an http error with its status and request id, whatever schema is asked for', async () => {
    let n = 0;
    for (const name of ERROR_FIXTURES) {
      const f: Fixture = loadFixture(name);
      const text = f.bodyText ?? JSON.stringify(f.body);
      for (const schema of [AccountSchema, AccountPageSchema]) {
        const r = await parseResponse(schema, responseOf(f.status, f.headers, text), { endpoint: 'GET /replay' });
        expect(r).toEqual({ ok: false, error: { kind: 'http', endpoint: 'GET /replay', requestId: f.headers['x-request-id'] ?? null, status: f.status } });
        n++;
      }
    }
    expect(n, 'error-fixture runs').toBe(4);
  });
  it('there is at least one error fixture and it is not 2xx', () => {
    expect(ERROR_FIXTURES.length).toBeGreaterThan(0);
    for (const name of ERROR_FIXTURES) expect(loadFixture(name).status).toBeGreaterThanOrEqual(400);
  });
});

describe('replay: a no-content endpoint (expect: no-content)', () => {
  const ctx = { endpoint: 'DELETE /replay' };
  const fx = (name: string): Fixture => loadFixture(name);
  const text = (f: Fixture): string => (f.bodyText !== undefined ? f.bodyText : JSON.stringify(f.body));
  it('every recorded empty answer (a 204, a 205) is ok with no value', async () => {
    expect(NO_CONTENT_GOOD.length, 'two or more good no-content fixtures are listed').toBeGreaterThanOrEqual(2);
    for (const name of NO_CONTENT_GOOD) {
      const f = fx(name);
      expect([204, 205], name).toContain(f.status);
      expect(await parseNoContent(responseOf(f.status, f.headers, text(f)), ctx), name).toEqual({ ok: true, value: undefined });
      // EMPTY means zero characters: a body of whitespace is a body (an unexpected response stays an error)
      expect(await parseNoContent(responseOf(f.status, f.headers, ' \n'), ctx), `${name}: whitespace is not empty`).toMatchObject({ ok: false, error: { kind: 'body', reason: 'unexpected-body' } });
      expect(await parseNoContent(responseOf(f.status, { ...f.headers, 'content-length': '5' }, ''), ctx), `${name}: content-length is not read`).toEqual({ ok: true, value: undefined });
    }
  });
  it('each recorded response that is not an empty 204 / 205 is a body error unexpected-body, carrying the request id', async () => {
    for (const name of NO_CONTENT_BAD) {
      const f = fx(name);
      const r = await parseNoContent(responseOf(f.status, f.headers, text(f)), ctx);
      expect(r, name).toEqual({ ok: false, error: { kind: 'body', endpoint: 'DELETE /replay', requestId: f.headers['x-request-id'] ?? null, reason: 'unexpected-body' } });
      expect(JSON.stringify(r), name).not.toContain('deleted');
    }
  });
  it('generated bad variants: every 2xx other than 204 / 205, with or without a body, and a body on 204 / 205, is unexpected-body', async () => {
    for (const name of NO_CONTENT_GOOD) {
      const f = fx(name);
      for (let status = 200; status < 300; status++) {
        for (const t of ['', '{}', 'null', 'x']) {
          const r = await parseNoContent(responseOf(status, f.headers, t), ctx);
          const empty = (status === 204 || status === 205) && t === '';
          if (empty) expect(r, `${name} ${status} ${t}`).toEqual({ ok: true, value: undefined });
          else expect(r, `${name} ${status} ${t}`).toMatchObject({ ok: false, error: { kind: 'body', reason: 'unexpected-body' } });
        }
      }
    }
  });
  it('a non-2xx is the usual http error, a failing body read is read-failed or the abort, and nothing throws', async () => {
    const e = fx('account-get.404.json');
    expect(await parseNoContent(responseOf(e.status, e.headers, text(e)), ctx)).toMatchObject({ ok: false, error: { kind: 'http', status: 404, requestId: 'req-5e20ab9917cd' } });
    expect(await parseNoContent(responseOf(204, {}, () => Promise.reject(new Error('boom'))), ctx)).toMatchObject({ ok: false, error: { kind: 'body', reason: 'read-failed' } });
    const c = new AbortController();
    c.abort();
    expect(await parseNoContent(responseOf(204, {}, () => Promise.reject(new Error('boom'))), { ...ctx, signal: c.signal })).toMatchObject({ ok: false, error: { kind: 'network', reason: 'abort' } });
    expect(await parseNoContent({ get status(): number { throw new Error('hostile'); }, headers: { get: () => null }, text: () => Promise.resolve('') }, ctx)).toMatchObject({ ok: false, error: { kind: 'body', reason: 'read-failed' } });
  });
  it('the default stays "a JSON body that passes the schema": the same empty 204 is `empty` for a schema endpoint', async () => {
    for (const name of NO_CONTENT_GOOD) {
      const f = fx(name);
      expect(await parseResponse(AccountSchema, responseOf(f.status, f.headers, ''), ctx), name).toMatchObject({ ok: false, error: { kind: 'body', reason: 'empty' } });
    }
  });
});
