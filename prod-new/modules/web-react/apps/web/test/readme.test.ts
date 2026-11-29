// provenance: candidate; ttl: 2027-06-30; subject: the README names every guard rule and every section it promises, and its worked example is labelled for the repository walk-through
// @vitest-environment node
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { ALLOW_LIST_RULES, RULES } from './support/rules.ts';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const readme = readFileSync(join(root, 'README.md'), 'utf8');

describe('README claims that can be checked by text', () => {
  it('names every guard rule in backticks, and says how many there are and how many are allow-lists', () => {
    expect(RULES.filter((r) => !readme.includes(`\`${r}\``))).toEqual([]);
    expect(readme).toContain('Twenty-two rules');
    expect(RULES).toHaveLength(22);
    expect(readme).toContain('FIVE are ALLOW-LISTS');
    expect(ALLOW_LIST_RULES).toHaveLength(5);
  });

  it('has the sections it promises', () => {
    for (const h of ['## The layer rule: who may do what', '## The seam', '## Data loading', '## `DataView`', '## Accessibility', '## Configuration', '## Adding a screen', '## What a DOM emulation cannot prove', '## Not here yet', '## Decisions']) expect(readme).toContain(h);
  });

  it('justifies having no server-state library and names the trigger for one', () => {
    expect(readme).toContain('Why no server-state library');
    expect(readme).toContain('WHAT WOULD TRIGGER ONE');
  });

  it('states the configuration and secret rules', () => {
    for (const phrase of ['VITE_API_BASE_URL', 'NO SECRET IS EVER IN THE BUNDLE', 'There is NO\ndefault URL', 'StartupError']) expect(readme.replace(/\r/g, '')).toContain(phrase);
  });

  it('the numbered steps are 1 to 4, each ends in how it is checked, and 1 to 3 are the labelled blocks; 4 is the typecheck and test run', () => {
    const steps = [...readme.matchAll(/^(\d+)\. [\s\S]*?\*Checked by:\s[^*]+\*/gm)].map((m) => Number(m[1]));
    expect(steps).toEqual([1, 2, 3, 4]);
    const labels = [...readme.matchAll(/<!-- (file|append): (\S+) step: (\d+) -->\n```\w*\n/g)].map((m) => `${m[1] ?? ''} ${m[2] ?? ''} ${m[3] ?? ''}`);
    expect(labels).toEqual(['file src/screens/AccountName.tsx 1', 'file test/AccountName.test.tsx 2', 'file src/App.tsx 3']);
  });

  it('the catalog block equals the lines the manifest needs and the workspace file lacks, and each pin is exact', () => {
    const block = readme.match(/<!-- catalog-block -->\n```\n([\s\S]*?)```/)?.[1] ?? '';
    expect(block.trim().split('\n').map((l) => l.trim())).toEqual(['"@vitejs/plugin-react": 6.3.0', 'vite: 8.3.8']);
  });
});
