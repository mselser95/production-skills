// provenance: candidate; ttl: 2027-06-30; subject: the gallery's stylesheets obey the ui package's token rule (no raw colour, length or duration, no variable the contract lacks)
// @vitest-environment node
import { contract, leafPaths } from '@ds-scope/theme';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { cssFindings } from './rules.ts';

/** The gallery's source directory, in the same design-system module as this package. The ONE place the path is written. */
const GALLERY_SRC = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..', 'apps', 'gallery', 'src');

function contractVars(): Set<string> {
  const out = new Set<string>();
  for (const path of leafPaths(contract)) {
    let node: unknown = contract;
    for (const key of path.split('.')) node = typeof node === 'object' && node !== null ? Reflect.get(node, key) : undefined;
    const m = typeof node === 'string' ? /^var\((--[\w-]+)\)$/.exec(node) : null;
    if (m?.[1] !== undefined) out.add(m[1]);
  }
  return out;
}
const KNOWN = contractVars();

function cssFiles(dir: string, rel = ''): string[] {
  return readdirSync(join(dir, rel), { withFileTypes: true }).flatMap((e) => {
    const next = join(rel, e.name);
    return e.isDirectory() ? cssFiles(dir, next) : e.name.endsWith('.css') ? [next] : [];
  });
}
const lines = (css: string, file: string): string[] => cssFindings(css, file, KNOWN).map((f) => `${f.file}:${f.line} ${f.rule} ${f.text}`);

describe('the gallery stylesheets', () => {
  it('exist where this test looks (an empty list is a failure, not a pass)', () => {
    expect(existsSync(GALLERY_SRC)).toBe(true);
    expect(cssFiles(GALLERY_SRC)).toContain('gallery.css');
    expect(KNOWN.has('--ds-space-inset-lg')).toBe(true);
  });

  it('have no finding under the ui package token rule', () => {
    const files = cssFiles(GALLERY_SRC);
    expect(files.length).toBeGreaterThan(0);
    expect(files.flatMap((f) => lines(readFileSync(join(GALLERY_SRC, f), 'utf8'), f))).toEqual([]);
  });

  it('the rule is live: a raw length is a finding, a token is not', () => {
    expect(lines('.a { margin: 12px; }', 'x.css')).toEqual(['x.css:1 raw-length 12px']);
    expect(lines('.a { margin: var(--ds-space-inset-lg); }', 'x.css')).toEqual([]);
  });
});
