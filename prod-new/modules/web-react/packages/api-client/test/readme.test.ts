// provenance: candidate; ttl: 2027-06-30; subject: the README states the error kinds, views, pins and lint selectors that the code and tests actually have
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { describeError } from '../src/index.ts';
import type { ApiError, ApiErrorKind } from '../src/index.ts';

const README = readFileSync(fileURLToPath(new URL('../README.md', import.meta.url)), 'utf8');

const KINDS: Record<ApiErrorKind, true> = { schema: true, http: true, network: true, body: true, request: true };
export const SELECTORS: readonly string[] = [
  "CallExpression[callee.name='fetch']",
  "CallExpression[callee.type='MemberExpression'][callee.property.name='fetch'][callee.object.name=/^(globalThis|window|self)$/]",
  "CallExpression[callee.property.name='json']",
  "TSAsExpression[expression.type='AwaitExpression']",
  "TSAsExpression[expression.property.name='value']",
];

const sections = (): string[] => [...README.matchAll(/^## (.+)$/gm)].map((m) => m[1] ?? '');

describe('README', () => {
  it('has the sections a user needs, in order', () => {
    expect(sections()).toEqual(['Validation library', 'What it guarantees', 'What it does not guarantee', 'Error kinds and what a UI shows', 'Adding an endpoint', 'Lint rule for a consuming app', 'Pins']);
  });
  it('has a table row for every error kind, and no row for a kind that does not exist', () => {
    const rows = [...README.matchAll(/^\| `([a-z]+)` \|/gm)].map((m) => m[1]).filter((r) => r !== 'kind'); // the header row
    expect(rows.sort()).toEqual(Object.keys(KINDS).sort());
  });
  it('names every view that describeError can return', () => {
    const samples: ApiError[] = [
      { kind: 'schema', endpoint: 'e', requestId: null, issues: [] },
      { kind: 'body', endpoint: 'e', requestId: null, reason: 'empty' },
      ...[401, 403, 404, 429, 400].map((status): ApiError => ({ kind: 'http', endpoint: 'e', requestId: null, status })),
      ...(['failed', 'timeout', 'abort'] as const).map((reason): ApiError => ({ kind: 'network', endpoint: 'e', reason })),
      { kind: 'request', endpoint: 'e', reason: 'bad-route' },
    ];
    const views = new Set(samples.map((s) => describeError(s).view));
    expect(views.size).toBe(10);
    for (const v of views) expect(README, v).toContain(`\`${v}\``);
  });
  it('shows the lint selectors verbatim, and each is a balanced bracket expression', () => {
    for (const s of SELECTORS) {
      expect(README, s).toContain(`"${s}"`);
      expect([...s].filter((c) => c === '[').length).toBe([...s].filter((c) => c === ']').length);
    }
    expect(README).toContain("assertionStyle: 'never'");
    expect(README).toContain('NOT VALIDATED');
  });
  it('the selectors in the README are exactly the tested list (a new selector must be added here too)', () => {
    const block = /'no-restricted-syntax': \['error',\n([\s\S]*?)\],\n/.exec(README)?.[1] ?? '';
    const found = [...block.matchAll(/selector: "([^"]+)"/g)].map((m) => m[1]);
    expect(found).toEqual([...SELECTORS]);
  });
  it('pins the library once, with the same exact version in the prose and in the catalog line', () => {
    const prose = /Zod (\d+\.\d+\.\d+), pinned exactly/.exec(README)?.[1];
    const line = /^ {2}zod: (\d+\.\d+\.\d+)$/m.exec(README)?.[1];
    expect(prose).toBeDefined();
    expect(line).toBe(prose);
  });
  it('makes no count claim that a test cannot check (no "N tests", "N fixtures", "N variants")', () => {
    expect(README).not.toMatch(/\b\d+ (tests|fixtures|variants|fields|schemas|kinds|mutants)\b/i);
    expect(README).not.toMatch(/\b(twenty|thirty|forty|fifty|dozen|hundred)\b(?! issues)/i);
  });
  it('is plain ASCII English', () => {
    expect(README).toMatch(/^[\x09\x0a\x20-\x7e]*$/);
  });
});
