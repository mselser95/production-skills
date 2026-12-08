import { spawnSync } from 'node:child_process';
import { existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { defineConfig } from '@playwright/test';
import { API_ORIGIN, APP_ORIGIN, APP_PORT, HOST, NOKEY_PORT, PROJECT_DEFS } from './e2e/support/constants.ts';

// The browser test tier: ONE engine (chromium) in three viewport classes. It tests the PRODUCTION build, served by the bundler's
// own `vite preview` (a static file server for checking a build locally: NOT for production use), against a fake API that replays
// the api-client's recorded fixtures. Ports are fixed (constants.ts) and `reuseExistingServer` is false: a stale server of an older
// build can never be the thing under test. The `NOKEY` build has no API address on purpose (flow F6).
// The projects (three widths under the light scheme, narrow-dark) are listed in e2e/support/constants.ts: the pre-flight reads the same list.

// Before anything starts (the main process only; a test worker loads this file too): the fixed ports must be free and no spec may import
// the runner package directly. A listener that accepts connections and never answers would otherwise hang the server start-up probe.
// A command line that replaces the reporters would drop the guard reporter (the run-time check that every test used the guarded
// fixture), so it is refused unless it only lists tests or names the guard reporter itself.
if (process.env['TEST_WORKER_INDEX'] === undefined) {
  const pre = spawnSync(process.execPath, [fileURLToPath(new URL('./e2e/support/preflight.ts', import.meta.url))], { encoding: 'utf8', timeout: 20_000 });
  if (pre.status !== 0) throw new Error(`the browser test tier refused to start:\n${pre.stdout}${pre.stderr}`);
  const argv = process.argv.slice(2);
  if (argv.some((a) => a.startsWith('--reporter')) && !argv.includes('--list') && !argv.some((a) => a.includes('guard-reporter'))) {
    throw new Error('the browser test tier refused to start: --reporter replaces the config reporters and so drops the guard reporter; add ./e2e/support/guard-reporter.ts to the list');
  }
}

// `E2E_PREVIEW_ONLY=1` (a speed switch for the selftest's mutants that only touch e2e/): serve the two outputs an EARLIER run built, without
// building them again. It is refused unless both output directories exist, and any other value is refused, and it is refused whenever `CI`
// is set (a CI run must never serve a build an earlier run left behind: the selftest, which runs under CI, unsets CI for the one process
// that uses the switch). Nothing checks that the outputs are fresh: a change under src/ needs the default path. The variable is unset in every
// normal run, which builds both outputs as before.
const previewOnly = process.env['E2E_PREVIEW_ONLY'] === '1';
if (process.env['TEST_WORKER_INDEX'] === undefined && process.env['E2E_PREVIEW_ONLY'] !== undefined) {
  if (process.env['CI'] !== undefined && process.env['CI'] !== '') throw new Error('E2E_PREVIEW_ONLY is not allowed when CI is set: a CI run builds both outputs itself and never serves a build an earlier run left behind');
  const missing = previewOnly ? ['main', 'nokey'].filter((d) => !existsSync(fileURLToPath(new URL(`./.e2e-out/${d}/index.html`, import.meta.url)))) : ['(value must be 1)'];
  if (missing.length > 0) throw new Error(`E2E_PREVIEW_ONLY is refused: ${previewOnly ? `no built output in .e2e-out/${missing.join(', .e2e-out/')}: run the tier once without it` : 'the only accepted value is 1'}`);
}

// The whole run is bounded: a hang can never exceed a few minutes. The environment may only SHORTEN the bound (the selftest does).
const bound = Number(process.env['E2E_GLOBAL_TIMEOUT_MS']);
const globalTimeout = Number.isFinite(bound) && bound > 0 ? Math.min(bound, 180_000) : 180_000;

export default defineConfig({
  testDir: 'e2e',
  testMatch: '**/*.spec.ts',
  forbidOnly: true,
  retries: 0,
  failOnFlakyTests: true,
  fullyParallel: true,
  workers: 2,
  globalTimeout,
  reporter: [['line'], ['json', { outputFile: '.e2e-report/results.json' }], ['./e2e/support/guard-reporter.ts']],
  outputDir: '.e2e-report/artifacts',
  use: { baseURL: APP_ORIGIN, trace: 'retain-on-failure' },
  // The accessibility scan's own self-test builds its pages in the test: nothing in it depends on the viewport or the scheme, so it runs in
  // ONE project (narrow); the scan itself runs in every project through every flow (fixtures.ts). The three width classes run under the
  // light scheme; ONE more project, `narrow-dark`, runs the same flows at the narrow width under `prefers-color-scheme: dark`, because the
  // theme ships a dark palette that no width class would ever show. The overflow and console guards run there too.
  projects: PROJECT_DEFS.map(({ name, width, scheme }) => ({
    name,
    use: { browserName: 'chromium' as const, viewport: { width, height: 800 }, colorScheme: scheme },
    ...(name === 'narrow' ? {} : { testIgnore: '**/a11y.spec.ts' }),
  })),
  webServer: [
    {
      command: 'node e2e/support/fake-api.ts',
      url: `${API_ORIGIN}/_health`,
      reuseExistingServer: false,
      timeout: 30_000,
    },
    {
      command: previewOnly ? `vite preview --outDir .e2e-out/main --host ${HOST} --port ${APP_PORT} --strictPort` : `vite build --outDir .e2e-out/main --emptyOutDir && vite preview --outDir .e2e-out/main --host ${HOST} --port ${APP_PORT} --strictPort`,
      url: APP_ORIGIN,
      env: { VITE_API_BASE_URL: API_ORIGIN },
      reuseExistingServer: false,
      timeout: 120_000,
    },
    {
      command: previewOnly ? `vite preview --outDir .e2e-out/nokey --host ${HOST} --port ${NOKEY_PORT} --strictPort` : `env -u VITE_API_BASE_URL vite build --outDir .e2e-out/nokey --emptyOutDir && vite preview --outDir .e2e-out/nokey --host ${HOST} --port ${NOKEY_PORT} --strictPort`,
      url: `http://${HOST}:${NOKEY_PORT}`,
      reuseExistingServer: false,
      timeout: 120_000,
    },
  ],
});
