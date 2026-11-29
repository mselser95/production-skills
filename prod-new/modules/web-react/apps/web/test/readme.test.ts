// provenance: candidate; ttl: 2027-06-30; subject: the README names every guard rule and every section it promises, and its worked example is labelled for the repository walk-through
// @vitest-environment node
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { ALLOW_LIST_RULES, RULES, checkSource } from './support/rules.ts';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const readme = readFileSync(join(root, 'README.md'), 'utf8');

const labels = (): { readonly path: string; readonly step: string; readonly body: string }[] =>
  [...readme.matchAll(/<!-- file: (\S+) step: (\d+) -->\n```\w*\n([\s\S]*?)```/g)].map((m) => ({ path: m[1] ?? '', step: m[2] ?? '', body: m[3] ?? '' }));

describe('README claims that can be checked by text', () => {
  it('names every guard rule in backticks, and says how many there are and how many are allow-lists', () => {
    expect(RULES.filter((r) => !readme.includes(`\`${r}\``))).toEqual([]);
    expect(readme).toContain('Twenty-seven rules');
    expect(RULES).toHaveLength(27);
    expect(readme).toContain('SIX are ALLOW-LISTS');
    expect(ALLOW_LIST_RULES).toHaveLength(6);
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

  it('the numbered steps are 1 to 5, each ends in how it is checked, and 1 to 4 are the labelled blocks; 5 is the typecheck and test run', () => {
    const steps = [...readme.matchAll(/^(\d+)\. [\s\S]*?\*Checked by:\s[^*]+\*/gm)].map((m) => Number(m[1]));
    expect(steps).toEqual([1, 2, 3, 4, 5]);
    expect(labels().map((b) => `${b.path} ${b.step}`)).toEqual(['src/source.ts 1', 'src/wiring.ts 1', 'test/support/fakes.ts 1', 'src/screens/AccountList.tsx 2', 'test/AccountList.test.tsx 3', 'src/App.tsx 4']);
  });

  it('the first three blocks are the shipped files plus the new lines: nothing shipped has drifted away from the worked example', () => {
    const norm = (t: string): string[] => t.replace(/PageOf, /g, '').replace(/, listAccounts/g, '').split('\n').filter((l) => l.trim() !== '' && !/listAccounts|listCalls|PAGE\b|PageOf/.test(l));
    for (const b of labels().filter((x) => x.step === '1')) expect(norm(b.body), b.path).toEqual(norm(readFileSync(join(root, b.path), 'utf8')));
  });

  it('every screen and the frame in the worked example pass the guard (nothing legitimate is refused), and the test block carries a provenance header', () => {
    for (const b of labels().filter((x) => x.path.startsWith('src/'))) expect(checkSource(b.path.replace(/^src\//, ''), b.body), b.path).toEqual([]);
    for (const b of labels().filter((x) => x.path.startsWith('test/') && x.path.endsWith('.test.tsx'))) expect(b.body.split('\n')[0]).toMatch(/^\/\/ provenance: candidate; ttl: \d{4}-\d{2}-\d{2}; subject: /);
  });

  it('the catalog block equals the lines the manifest needs and the workspace file lacks, and each pin is exact', () => {
    const block = readme.match(/<!-- catalog-block -->\n```\n([\s\S]*?)```/)?.[1] ?? '';
    expect(block.trim().split('\n').map((l) => l.trim())).toEqual(['"@vitejs/plugin-react": 6.3.0', 'vite: 8.3.8']);
  });
});

describe('the README says how to proceed when the guard refuses something legitimate', () => {
  const section = readme.match(/## When the guard refuses something legitimate\n([\s\S]*?)\n## /)?.[1] ?? '';
  it('has the section, with the numbered procedure 1 to 5 and every list and mechanism it names', () => {
    expect(section.length).toBeGreaterThan(500);
    expect([...section.matchAll(/^(\d+)\. /gm)].map((m) => Number(m[1]))).toEqual([1, 2, 3, 4, 5]);
    for (const word of ['APP_GLOBALS', 'ALLOW', 'ALLOW_COUNT', 'URL_LITERALS', 'appPath', 'STALE', '<select>', '<ol>', 'NOT supported']) expect(section, word).toContain(word);
  });
  it('names the workaround for JSX text that looks like a statement, and where each `unterminated-jsx` finding sits', () => {
    expect(section).toContain('TEXT THAT LOOKS LIKE CODE');
    expect(section).toContain("{'type A = admin, owner or guest'}");
    expect(readme).toContain('it sits ON the statement line and names the `<` line in its text');
    expect(readme).toContain('for a closing tag that does not match');
  });
  it('does not claim the approximation cannot invent a finding, and does not advise prose with a comma', () => {
    expect(readme).not.toMatch(/cannot invent a finding/);
    expect(readme).not.toMatch(/write prose with a comma/);
    expect(readme).not.toMatch(/without an apostrophe/);
    expect(readme).not.toMatch(/ARITHMETIC_ALLOWED/);
  });
  it('says what the key identifies: ONE hook instance, never a shared request', () => {
    expect(readme).toContain('identifies the request of ONE hook instance');
    expect(readme).not.toMatch(/same key are the same request/);
  });
});
