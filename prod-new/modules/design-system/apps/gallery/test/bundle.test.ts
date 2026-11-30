import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { build } from 'vite';
import { afterAll, describe, expect, it } from 'vitest';
import { bundleModuleIds, forbiddenModules, rowsSupportStub } from '../rows-support-stub.ts';

const GALLERY = fileURLToPath(new URL('..', import.meta.url));

interface Output {
  readonly output: readonly { readonly type: string; readonly moduleIds?: readonly string[]; readonly modules?: Readonly<Record<string, unknown>> }[];
}
const idsOf = (result: unknown): string[] => (Array.isArray(result) ? result : [result]).flatMap((r) => bundleModuleIds(Object.fromEntries((r as Output).output.map((o, i) => [String(i), o]))));

describe('what a browser bundle must not contain', () => {
  it('names the test tooling and the package test tree, and lets a rows file and the public code through', () => {
    const bad = [
      '/w/node_modules/.pnpm/vitest@5.1.1_x/node_modules/vitest/dist/index.js',
      '/w/node_modules/.pnpm/@testing-library+react@16.0.0_y/node_modules/@testing-library/react/dist/index.js',
      '/w/node_modules/@testing-library/dom/dist/queries.js',
      '/w/packages/ui/test/support/a11y.ts',
      '/w/packages/ui/test/support/form.ts?x=1',
    ];
    const fine = ['/w/packages/ui/test/rows/Switch.rows.tsx', '/w/packages/ui/src/components/Switch/Switch.tsx', '/w/node_modules/react/index.js', '\0ds-gallery-rows-support', '/w/apps/gallery/src/discover.ts'];
    expect(forbiddenModules([...bad, ...fine])).toEqual(bad);
  });
  it('reads module ids from a built chunk, from either list the bundler provides', () => {
    expect(bundleModuleIds({ a: { type: 'chunk', moduleIds: ['/x.ts'] }, b: { type: 'chunk', modules: { '/y.ts': {} } }, c: { type: 'asset' } })).toEqual(['/x.ts', '/y.ts']);
  });
});

describe('the gallery bundle', () => {
  it('holds every rows file and the stub, and no test runner, testing library or test-tree helper', async () => {
    const result = await build({
      root: GALLERY,
      configFile: join(GALLERY, 'vite.config.ts'),
      logLevel: 'silent',
      build: { write: false, lib: { entry: join(GALLERY, 'src/discover.ts'), formats: ['es'], fileName: 'bundle' }, rollupOptions: { external: ['react', 'react/jsx-runtime', 'react-dom'] } },
    });
    const ids = idsOf(result);
    expect(ids.some((id) => /[\\/]test[\\/]rows[\\/]Switch\.rows\.tsx$/.test(id)), 'the rows are bundled (the check sees something)').toBe(true);
    expect(ids, 'the stub answers the rows files').toContain('\0ds-gallery-rows-support');
    expect(forbiddenModules(ids)).toEqual([]);
  }, 60_000);
});

describe('the plugin refuses a rows file that takes a helper of the package test tree', () => {
  const dirs: string[] = [];
  afterAll(() => {
    for (const d of dirs) rmSync(d, { recursive: true, force: true });
  });
  // A scratch package: packages/ui/{src,test/{rows,support}}, one rows file with the given import line, and an entry that imports the rows file.
  const bundleWith = async (rowsImport: string): Promise<void> => {
    const root = mkdtempSync(join(tmpdir(), 'ds-gallery-plugin-'));
    dirs.push(root);
    const ui = join(root, 'packages', 'ui');
    for (const d of ['src', 'test/rows', 'test/support']) mkdirSync(join(ui, d), { recursive: true });
    writeFileSync(join(ui, 'src', 'pub.ts'), 'export const pub = 1;\n');
    writeFileSync(join(ui, 'test', 'support', 'form.ts'), 'export const inputOf = (e: unknown) => e;\n');
    writeFileSync(join(ui, 'test', 'support', 'a11y.ts'), 'export const roleOf = (e: unknown) => e;\n');
    writeFileSync(join(ui, 'test', 'support', 'rendered.ts'), 'export const declareCallbacks = () => (n: unknown) => n;\nexport const makeSpy = () => 1;\n');
    writeFileSync(join(ui, 'test', 'rows', 'Other.rows.tsx'), 'export const rows = [];\n');
    writeFileSync(join(ui, 'test', 'rows', 'Zed.rows.tsx'), `${rowsImport}\nexport const rows = [];\n`);
    writeFileSync(join(root, 'entry.ts'), "import { rows } from './packages/ui/test/rows/Zed.rows.tsx';\nexport default rows;\n");
    await build({ root, configFile: false, logLevel: 'silent', plugins: [rowsSupportStub()], build: { write: false, lib: { entry: join(root, 'entry.ts'), formats: ['es'], fileName: 'x' } } });
  };
  it('accepts the one stubbed value and the package public code', async () => {
    await expect(bundleWith("import { declareCallbacks } from '../support/rendered.ts';\nimport { pub } from '../../src/pub.ts';\nexport const c = declareCallbacks()(['a']) && pub;")).resolves.toBeUndefined();
  });
  it('accepts the one stubbed value however the import is spelled', async () => {
    await expect(bundleWith("import { declareCallbacks } from '../support/rendered.js';\nexport const c = declareCallbacks;")).resolves.toBeUndefined();
    await expect(bundleWith("import { declareCallbacks } from '../support/rendered';\nexport const c = declareCallbacks;")).resolves.toBeUndefined();
  });
  it.each([
    ['inputOf', "import { inputOf } from '../support/form.ts';\nexport const x = inputOf;", /Zed\.rows\.tsx.*'\.\.\/support\/form\.ts'/s],
    ['roleOf', "import { roleOf } from '../support/a11y.ts';\nexport const x = roleOf;", /Zed\.rows\.tsx.*'\.\.\/support\/a11y\.ts'/s],
    ['another value of rendered.ts', "import { makeSpy } from '../support/rendered.ts';\nexport const x = makeSpy;", /Zed\.rows\.tsx takes makeSpy from/],
    ['a namespace import of rendered.ts', "import * as r from '../support/rendered.ts';\nexport const x = r.makeSpy;", /Zed\.rows\.tsx takes a namespace import/],
    ['a namespace import spelled with .js', "import * as r from '../support/rendered.js';\nexport const x = r.makeSpy;", /Zed\.rows\.tsx takes a namespace import \(\*\) from '\.\.\/support\/rendered\.js'/],
    ['a namespace import spelled with no extension', "import * as r from '../support/rendered';\nexport const x = r.makeSpy;", /Zed\.rows\.tsx takes a namespace import \(\*\) from '\.\.\/support\/rendered'/],
    ['a default import spelled with .js', "import r from '../support/rendered.js';\nexport const x = r;", /takes a default import/],
    ['a dynamic import()', "export const x = import('../support/rendered.ts');", /Zed\.rows\.tsx takes the whole module with import\(\)/],
    ['a dynamic import() spelled with .js, inside a function', "export const x = async () => (await import('../support/rendered.js')).makeSpy;", /takes the whole module with import\(\)/],
    ['a re-export of rendered.ts', "export { makeSpy } from '../support/rendered.ts';", /Zed\.rows\.tsx takes an export-from/],
    ['a sibling rows file', "import { rows as r } from './Other.rows.tsx';\nexport const x = r;", /Zed\.rows\.tsx/],
  ])('fails the build naming the rows file and the import: %s', async (_name, line, message) => {
    await expect(bundleWith(line)).rejects.toThrow(message);
  });
});
