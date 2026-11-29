import { readdirSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { discover } from '../src/discover.ts';
import { CHECKS, KNOWN_FAILURES } from '../e2e/support/known-failures.ts';

const ROWS_DIR = fileURLToPath(new URL('../../../packages/ui/test/rows/', import.meta.url));

describe('row discovery', () => {
  const rows = discover();

  it('finds rows from every rows file of the ui package, with no list kept here', () => {
    const files = readdirSync(ROWS_DIR).filter((f) => f.endsWith('.rows.tsx'));
    expect(files.length).toBeGreaterThan(0);
    for (const f of files) expect(rows.some((r) => r.file === f), `${f} contributes a row`).toBe(true);
  });

  it('gives every row a unique address and an element to render', () => {
    expect(new Set(rows.map((r) => `${r.component}/${r.id}`)).size).toBe(rows.length);
    for (const r of rows) expect(typeof r.render(), r.id).toBe('object');
  });

  it('refuses a rows file with no list, a malformed row and two rows with one address', () => {
    expect(() => discover({ '/x/A.rows.tsx': {} })).toThrow(/no non-empty/);
    expect(() => discover({ '/x/A.rows.tsx': { rows: [{ component: 'A' }] } })).toThrow(/not \{ component, state, render \}/);
    const row = { component: 'A', state: 'One two', render: () => null };
    expect(() => discover({ '/x/A.rows.tsx': { rows: [row, { ...row, state: 'one-two' }] } })).toThrow(/no unique address/);
  });
});

describe('the known-failure list', () => {
  const rows = discover();

  it('names only real checks and real rows, once each, each with a reason', () => {
    const seen = new Set<string>();
    for (const k of KNOWN_FAILURES) {
      expect(CHECKS as readonly string[]).toContain(k.check);
      expect(rows.some((r) => r.component === k.component && r.id === k.row), `${k.check} ${k.component}/${k.row} is a row`).toBe(true);
      expect(k.reason.trim().length).toBeGreaterThan(10);
      expect(k.match.length, `${k.check} ${k.component}/${k.row} names the problems it excuses`).toBeGreaterThan(0);
      const key = `${k.check} ${k.component}/${k.row} ${(k.projects ?? []).join(',')}`;
      expect(seen.has(key), `${key} listed twice`).toBe(false);
      seen.add(key);
    }
  });
});
