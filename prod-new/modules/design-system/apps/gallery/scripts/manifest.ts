import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createServer } from 'vite';
import { diffPages } from '../e2e/support/manifest.ts';
import type { ManifestPage } from '../e2e/support/manifest.ts';
import { rowsSupportStub } from '../rows-support-stub.ts';

// `node scripts/manifest.ts <out.json>`: writes the list of every discovered row, `{ rows: [{ component, state, id, file }] }`. The browser
// specs read it at collection time to make one test per row. The rows are found by the SAME module the app uses (src/discover.ts), loaded
// through the bundler's server-side loader, so the list cannot differ from what the app renders.

const out = process.argv[2];
if (out === undefined) throw new Error('usage: node scripts/manifest.ts <out.json>');
const root = fileURLToPath(new URL('..', import.meta.url));
const server = await createServer({
  root,
  configFile: false,
  logLevel: 'error',
  appType: 'custom',
  server: { middlewareMode: true, hmr: false, watch: null },
  optimizeDeps: { noDiscovery: true },
  plugins: [rowsSupportStub()],
});
try {
  const mod = (await server.ssrLoadModule('/src/discover.ts')) as { discover: () => { component: string; state: string; id: string; file: string }[] };
  const rows = mod.discover().map(({ component, state, id, file }) => ({ component, state, id, file }));
  // The docs pages. The manifest lists what the REGISTRY (src/docs/pages.ts) holds; the expected set is built from the three page lists and the three seeded overviews, which
  // the registry spreads. A page that a list has and the registry lacks (or the reverse) fails here, so the browser tier refuses to start.
  const reg = (await server.ssrLoadModule('/src/docs/pages.ts')) as { PAGES: ManifestPage[] };
  // ONE named export per section: the section's own list (components also exports its lazy part, which its list contains: reading every array export would count those pages twice).
  const LIST_EXPORTS = { foundations: 'FOUNDATIONS_PAGES', components: 'COMPONENT_DOCS_PAGES', patterns: 'PATTERN_PAGES' } as const;
  const lists = await Promise.all(
    Object.entries(LIST_EXPORTS).map(async ([d, name]) => {
      const list = ((await server.ssrLoadModule(`/src/docs/${d}/index.ts`)) as Record<string, unknown>)[name];
      if (!Array.isArray(list) || !list.every((p): p is ManifestPage => typeof p === 'object' && p !== null && typeof Reflect.get(p, 'section') === 'string' && typeof Reflect.get(p, 'slug') === 'string' && typeof Reflect.get(p, 'title') === 'string')) throw new Error(`src/docs/${d}/index.ts does not export ${name} as a list of pages`);
      return list;
    }),
  );
  const seeded: ManifestPage[] = ['foundations', 'components', 'patterns'].map((section) => ({ section, slug: 'overview', title: 'Overview' }));
  const pick = ({ section, slug, title }: ManifestPage): ManifestPage => ({ section, slug, title });
  const pages = reg.PAGES.map(pick);
  const expected = [...seeded, ...lists.flat().map(pick)];
  const problems = diffPages(pages, expected);
  if (problems.length > 0) throw new Error(`the docs page manifest is out of step with the page lists:\n${problems.join('\n')}`);
  mkdirSync(dirname(out), { recursive: true });
  writeFileSync(out, `${JSON.stringify({ rows, pages }, null, 2)}\n`);
  console.log(`manifest: ${rows.length} rows, ${pages.length} pages -> ${out}`);
} finally {
  await server.close();
}
