import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { defineConfig } from '@playwright/test';
import { APP_ORIGIN, APP_PORT, HOST, PROJECT_DEFS, SPEC_PROJECTS } from './e2e/support/constants.ts';
import { MANIFEST_PATH } from './e2e/support/manifest.ts';

// The gallery's browser test tier: ONE engine in three viewport classes plus a dark-scheme narrow one, over the PRODUCTION build of the
// gallery, served by the bundler's own preview server. It is the web app's tier without the fake API (the gallery calls none), and it uses the same
// runner, the same image (e2e/runner-image) and the same shared support files. The port is fixed (constants.ts) and `reuseExistingServer` is false:
// a stale server of an older build can never be the thing under test.

// Before anything starts (the main process only; a test worker loads this file too): the shared pre-flight (ports free, no spec imports the runner or the
// scan library directly), then the row manifest is written (specs make one test per row at collection time). A command line that replaces the reporters would
// drop the guard reporter, so it is refused unless it only lists tests or names the guard reporter itself.
if (process.env['TEST_WORKER_INDEX'] === undefined) {
  const pre = spawnSync(process.execPath, [fileURLToPath(new URL('./e2e/support/preflight.ts', import.meta.url))], { encoding: 'utf8', timeout: 20_000 });
  if (pre.status !== 0) throw new Error(`the browser test tier refused to start:\n${pre.stdout}${pre.stderr}`);
  const man = spawnSync(process.execPath, [fileURLToPath(new URL('./scripts/manifest.ts', import.meta.url)), MANIFEST_PATH], { encoding: 'utf8', timeout: 60_000 });
  if (man.status !== 0) throw new Error(`the row manifest could not be written:\n${man.stdout}${man.stderr}`);
  const argv = process.argv.slice(2);
  if (argv.some((a) => a.startsWith('--reporter')) && !argv.includes('--list') && !argv.some((a) => a.includes('guard-reporter'))) {
    throw new Error('the browser test tier refused to start: --reporter replaces the config reporters and so drops the guard reporter; add ./e2e/support/guard-reporter.ts to the list');
  }
}

// The whole run is bounded: a hang can never exceed a few minutes. The environment may only SHORTEN the bound.
const bound = Number(process.env['E2E_GLOBAL_TIMEOUT_MS']);
const globalTimeout = Number.isFinite(bound) && bound > 0 ? Math.min(bound, 240_000) : 240_000;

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
  // Every row goes through the state check in all four projects (rows.spec.ts); a spec named in SPEC_PROJECTS runs only in the projects it lists.
  projects: PROJECT_DEFS.map(({ name, width, scheme }) => ({
    name,
    use: { browserName: 'chromium' as const, viewport: { width, height: 800 }, colorScheme: scheme },
    testIgnore: Object.entries(SPEC_PROJECTS)
      .filter(([, projects]) => !(projects as readonly string[]).includes(name))
      .map(([file]) => `**/${file}`),
  })),
  webServer: [
    {
      command: `vite build --outDir .e2e-out/gallery --emptyOutDir && vite preview --outDir .e2e-out/gallery --host ${HOST} --port ${APP_PORT} --strictPort`,
      url: APP_ORIGIN,
      reuseExistingServer: false,
      timeout: 120_000,
    },
  ],
});
