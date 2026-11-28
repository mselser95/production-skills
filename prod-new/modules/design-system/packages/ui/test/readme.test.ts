// provenance: candidate; ttl: 2027-06-30; subject: the README names every guard rule, states its limits, and its worked example is labelled for the repository walk-through
// @vitest-environment node
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { RULES } from './rules.ts';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const readme = readFileSync(join(root, 'README.md'), 'utf8');
const pkgText = readFileSync(join(root, 'package.json'), 'utf8');

describe('README claims that can be checked by text', () => {
  it('names every guard rule in backticks', () => {
    expect(RULES.filter((r) => !readme.includes(`\`${r}\``))).toEqual([]);
  });

  it('states what a DOM emulation cannot prove', () => {
    for (const phrase of ['layout and overflow', 'real focus ring', '`:focus-visible` heuristics', 'pointer versus keyboard modality']) expect(readme).toContain(phrase);
  });

  it('lists the token exemptions: 0, the 1px hairline, 0s, the colour keywords', () => {
    for (const phrase of ['`0` with any unit', '`1px` hairline', '`0s`', '`transparent`', '`currentcolor`']) expect(readme).toContain(phrase);
  });

  it('labels each file of the worked example, and the index line to append', () => {
    const labels = [...readme.matchAll(/<!-- (file|append): (\S+) -->\n```\w*\n/g)].map((m) => `${m[1] ?? ''} ${m[2] ?? ''}`);
    expect(labels).toEqual([
      'file src/components/Divider/Divider.tsx',
      'file src/components/Divider/Divider.css',
      'file src/components/Divider/Divider.test.tsx',
      'append src/index.ts',
    ]);
  });

  it('says React is a peer dependency and no server components are used', () => {
    expect(readme).toContain('PEER dependencies');
    expect(readme).toContain('no React Server Components');
  });

  it('every catalog line the README asks for is a dependency of the package', () => {
    const block = /ADD to `monorepo-root\/pnpm-workspace.yaml`[^`]*\n\n```\n([^`]*)```/.exec(readme)?.[1] ?? '';
    const names = block.split('\n').filter((l) => l.trim() !== '').map((l) => l.trim().split(':')[0]?.replace(/"/g, '') ?? '');
    expect(names.length).toBeGreaterThanOrEqual(8);
    for (const n of names) expect(pkgText, n).toContain(`"${n}"`);
  });
});
