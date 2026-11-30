import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { defineConfig } from '@playwright/test';
import { APP_ORIGIN, APP_PORT, HOST, PROJECT_DEFS, SPEC_PROJECTS } from './e2e/support/constants.ts';
import { KNOWN_FAILURES, KNOWN_FAILURES_PINNED } from './e2e/support/known-failures.ts';
import { validateKnownFailures } from './e2e/support/known-failures-check.ts';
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
  // The known-failure list is judged as a VALUE (its size against the pin, each entry's check, reason and patterns), never from its source text.
  const kf = validateKnownFailures(KNOWN_FAILURES, KNOWN_FAILURES_PINNED);
  if (kf.length > 0) throw new Error(`the browser test tier refused to start:\n${kf.join('\n')}`);
  const man = spawnSync(process.execPath, [fileURLToPath(new URL('./scripts/manifest.ts', import.meta.url)), MANIFEST_PATH], { encoding: 'utf8', timeout: 60_000 });
  if (man.status !== 0) throw new Error(`the row manifest could not be written:\n${man.stdout}${man.stderr}`);
  const argv = process.argv.slice(2);
  if (argv.some((a) => a.startsWith('--reporter')) && !argv.includes('--list') && !argv.some((a) => a.includes('guard-reporter'))) {
    throw new Error('the browser test tier refused to start: --reporter replaces the config reporters and so drops the guard reporter; add ./e2e/support/guard-reporter.ts to the list');
  }
}

// The whole run is bounded: a hang can never exceed a few minutes. The environment may only SHORTEN the bound.
// The bound is 360 s (it was 240 s), RAISED and not cut, on these measurements (271 tests, 2 workers, 2 CPUs): the tests cost 398 test-seconds in all, so the wall
// is 398 / 2 plus startup, and it follows the host's load: 212 s on a host at load average 18 (a review under two CPU hogs measured 215 s), against about 0.27 s a test
// on an idle one (a 63-test selection took 16.5 s). 240 s left 11 % margin exactly where the load is; 360 s is 1.7 times the loaded wall and still ends a hang.
// Nothing was cut because nothing in it is duplicated work the guard allows removing: every row is opened by each check that needs its own page state, and each of those
// tests pays the shared fixture's two accessibility scans (the guard is pinned, see the suite), which is the bulk of the per-test cost; the four projects of rows.spec.ts and
// the dark pass of the focus ring each answer a question the others cannot (width, palette).
const bound = Number(process.env['E2E_GLOBAL_TIMEOUT_MS']);
const globalTimeout = Number.isFinite(bound) && bound > 0 ? Math.min(bound, 360_000) : 360_000;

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
