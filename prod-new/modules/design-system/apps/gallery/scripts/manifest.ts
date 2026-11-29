import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createServer } from 'vite';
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
  mkdirSync(dirname(out), { recursive: true });
  writeFileSync(out, `${JSON.stringify({ rows }, null, 2)}\n`);
  console.log(`manifest: ${rows.length} rows -> ${out}`);
} finally {
  await server.close();
}
