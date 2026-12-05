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

  it('lists the token exemptions: 0, the visually-hidden 1px, 0s, the colour keywords, the unitless table', () => {
    for (const phrase of ['`0` with any unit', 'visually-hidden idiom', '`0s`', '`transparent`', '`currentcolor`', 'NEVER `z-index`, `font-weight` or `line-height`']) expect(readme).toContain(phrase);
  });

  it('says what to do when the contract has no token, and names the file and the test', () => {
    for (const phrase of ['When the contract has no token for what you need', 'packages/theme/src/contract.ts', 'packages/theme/test/theme.test.ts', 'Never write the literal']) expect(readme).toContain(phrase);
  });

  it('gives the user-event import form that passes tsc under nodenext, and the shipped tests use it', () => {
    expect(readme).toContain("import { userEvent } from '@testing-library/user-event';");
    expect(readme).toContain('TS2339');
    expect(/import\s+userEvent\s+from/.test(readme.replace(/`import userEvent from \.\.\.`/g, ''))).toBe(false);
  });

  it('labels each file of the worked example and the index line to append, each with the step it performs', () => {
    const labels = [...readme.matchAll(/<!-- (file|append|insert): (\S+) step: (\d+) -->\n```\w*\n/g)].map((m) => `${m[1] ?? ''} ${m[2] ?? ''} ${m[3] ?? ''}`);
    expect(labels).toEqual([
      'file src/components/ExampleWidget/ExampleWidget.tsx 1',
      'file src/components/ExampleWidget/ExampleWidget.css 2',
      'file src/components/ExampleWidget/ExampleWidget.test.tsx 3',
      'file test/rows/ExampleWidget.rows.tsx 4',
      'append src/index.ts 5',
      'insert README.md 6',
      'append README.md 6',
    ]);
  });

  it('the numbered steps are 1 to 7, each ends in how it is checked, and 1 to 6 are the labelled blocks (6 is the README text); 7 is the typecheck and test run', () => {
    const steps = [...readme.matchAll(/^(\d+)\. [\s\S]*?\*Checked by:\s[^*]+\*/gm)].map((m) => Number(m[1]));
    expect(steps).toEqual([1, 2, 3, 4, 5, 6, 7]);
    const blocks = [...readme.matchAll(/<!-- (?:file|append|insert): \S+ step: (\d+) -->/g)].map((m) => Number(m[1]));
    expect(blocks).toEqual([1, 2, 3, 4, 5, 6, 6]);
  });

  it('says React is a peer dependency and no server components are used', () => {
    expect(readme).toContain('PEER dependencies');
    expect(readme).toContain('no React Server Components');
  });

  it('every catalog line the README asks for is a dependency of the package', () => {
    const block = /<!-- catalog-block -->\n```\n([^`]*)```/.exec(readme)?.[1] ?? '';
    const names = block.split('\n').filter((l) => l.trim() !== '').map((l) => l.trim().split(':')[0]?.replace(/"/g, '') ?? '');
    expect(names.length).toBeGreaterThanOrEqual(8);
    for (const n of names) expect(pkgText, n).toContain(`"${n}"`);
  });
});
