// provenance: candidate; ttl: 2027-06-30; subject: every component exported from src/index.ts has its story (test/rows/<Name>.rows.tsx, which the gallery renders) with at least one row, and every rows file names an exported component
import { readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import * as ui from '../src/index.ts';
import { uncoveredComponents } from './support/rendered.ts';

const HERE = dirname(fileURLToPath(import.meta.url));
const ROWS_DIR = join(HERE, 'rows');

/** The gallery's rule (apps/gallery/src/discover.ts): every `*.rows.tsx` file directly in test/rows. */
const ROWS_SUFFIX = '.rows.tsx';

/** A sub-part exported next to its parent and shown by the parent's story: it has no rows file of its own. */
const SUB_PARTS: Readonly<Record<string, string>> = { Radio: 'RadioGroup' };

/** The components of a module namespace: the RUNTIME rule of support/rendered.ts `uncoveredComponents` (a PascalCase-initial function export); types do not exist at runtime, so `export type` never counts. */
export function exportedComponents(ns: Readonly<Record<string, unknown>>): string[] {
  return Object.entries(ns).filter(([name, value]) => /^[A-Z]/.test(name) && typeof value === 'function').map(([name]) => name).sort();
}

/** The component each rows file is the story of (`Button.rows.tsx` -> `Button`), for the files the gallery would take. */
export function rowsFileComponents(fileNames: readonly string[]): string[] {
  return fileNames.filter((f) => f.endsWith(ROWS_SUFFIX)).map((f) => f.slice(0, -ROWS_SUFFIX.length)).sort();
}

/** Every way the two lists disagree, each naming the exact component or file; an empty list on either side is itself a finding. */
export function storyGaps(components: readonly string[], storyNames: readonly string[], rowCounts: Readonly<Record<string, number>>): string[] {
  const gaps: string[] = [];
  if (components.length === 0) gaps.push('no component parsed from src/index.ts');
  if (storyNames.length === 0) gaps.push('no rows file found in test/rows');
  for (const c of components) {
    if (c in SUB_PARTS) continue;
    if (!storyNames.includes(c)) gaps.push(`${c} is exported from src/index.ts and has no test/rows/${c}${ROWS_SUFFIX}`);
  }
  for (const s of storyNames) {
    if (!components.includes(s)) gaps.push(`test/rows/${s}${ROWS_SUFFIX} names no component exported from src/index.ts`);
    else if ((rowCounts[s] ?? 0) === 0) gaps.push(`test/rows/${s}${ROWS_SUFFIX} has no rows`);
  }
  return gaps;
}

const rowFileNames = readdirSync(ROWS_DIR).filter((f) => f.endsWith(ROWS_SUFFIX));
const storyNames = rowsFileComponents(rowFileNames);
const rowCounts: Record<string, number> = {};
for (const name of storyNames) {
  const mod: unknown = await import(`./rows/${name}.rows.tsx`);
  const rows: unknown = typeof mod === 'object' && mod !== null ? Reflect.get(mod, 'rows') : undefined;
  rowCounts[name] = Array.isArray(rows) ? rows.length : 0;
}
const components = exportedComponents(ui);

describe('story coverage: src/index.ts components and test/rows/*.rows.tsx, both ways', () => {
  it('the real package has no gap', () => {
    expect(storyGaps(components, storyNames, rowCounts)).toEqual([]);
  });

  it('the parse is not vacuous: known components and stories are found', () => {
    expect(components).toContain('Button');
    expect(components).toContain('DataTable');
    expect(components).not.toContain('BUTTON_SIZES');
    expect(components).not.toContain('paginationWindow');
    expect(storyNames).toContain('Button');
  });

  it('the sub-part table is exactly Radio -> RadioGroup, and no exempt part has a rows file of its own', () => {
    expect(SUB_PARTS).toEqual({ Radio: 'RadioGroup' });
    for (const part of Object.keys(SUB_PARTS)) expect(storyNames, `${part} is exempt and has its own rows file`).not.toContain(part);
  });

  it('the component rule agrees with rendered.test on the real index', () => {
    expect(components).toEqual(uncoveredComponents(ui, []));
  });

  it('the rule: an acronym name counts; a constant, a camelCase function, a type alias and a commented-out export do not; an alias counts under its new name', async () => {
    const src = "// export function Commented() {}\nfunction OTPInput() {}\nfunction helper() {}\nexport { OTPInput, helper, OTPInput as Aliased };\nexport const BUTTON_SIZES = ['s'];\n";
    const ns: Record<string, unknown> = await import(/* @vite-ignore */ `data:text/javascript,${encodeURIComponent(src)}`);
    expect(exportedComponents(ns)).toEqual(['Aliased', 'OTPInput']);
  });

  it('`export *` is counted', async () => {
    const inner = `data:text/javascript,${encodeURIComponent('export function Inner() {}')}`;
    const ns: Record<string, unknown> = await import(/* @vite-ignore */ `data:text/javascript,${encodeURIComponent(`export * from '${inner}';`)}`);
    expect(exportedComponents(ns)).toEqual(['Inner']);
  });

  const COMPS = ['Alpha', 'Beta'];
  const COUNTS = { Alpha: 2, Beta: 1 };

  it('the synthetic pair is clean, so the next cases isolate one defect each', () => {
    expect(storyGaps(COMPS, ['Alpha', 'Beta'], COUNTS)).toEqual([]);
  });

  it('a missing rows file is named exactly', () => {
    expect(storyGaps(COMPS, ['Alpha'], COUNTS)).toEqual(['Beta is exported from src/index.ts and has no test/rows/Beta.rows.tsx']);
  });

  it('a rows file for a name the index does not export is named exactly', () => {
    expect(storyGaps(COMPS, ['Alpha', 'Beta', 'Ghost'], { ...COUNTS, Ghost: 1 })).toEqual(['test/rows/Ghost.rows.tsx names no component exported from src/index.ts']);
  });

  it('an empty export list, an empty rows list and an empty rows file each fail', () => {
    expect(storyGaps([], ['Alpha'], COUNTS)).toContain('no component parsed from src/index.ts');
    expect(storyGaps(COMPS, [], COUNTS)).toContain('no rows file found in test/rows');
    expect(storyGaps(COMPS, ['Alpha', 'Beta'], { ...COUNTS, Beta: 0 })).toEqual(['test/rows/Beta.rows.tsx has no rows']);
    expect(exportedComponents({})).toEqual([]);
  });

  it('only the gallery pattern counts: other files in the directory are not stories', () => {
    expect(rowsFileComponents(['A.rows.tsx', 'B.tsx', 'C.rows.ts', 'README.md'])).toEqual(['A']);
  });
});
