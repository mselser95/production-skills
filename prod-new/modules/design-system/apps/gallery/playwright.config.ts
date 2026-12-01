import { spawnSync } from 'node:child_process';
import { mkdirSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { defineConfig } from '@playwright/test';
import { APP_ORIGIN, APP_PORT, HOST, PROJECT_DEFS, SPEC_PROJECTS } from './e2e/support/constants.ts';
import { KNOWN_FAILURES, KNOWN_FAILURES_PINNED } from './e2e/support/known-failures.ts';
import { validateKnownFailures } from './e2e/support/known-failures-check.ts';
import { MANIFEST_PATH, readManifest } from './e2e/support/manifest.ts';
import { CEILING_MS, WORKERS, planFor } from './e2e/support/time-limit.ts';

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

// The whole run is bounded, and the bound FOLLOWS THE SIZE: e2e/support/time-limit.ts derives it from the number of tests the manifest says will run
// (base + tests x per-test budget / workers, constants and the measurements behind them are written there), for the projects the command line selects (matched the way the runner
// matches them: case-insensitive, `*` a wildcard; a pattern that matches nothing takes the whole tier's limit), so a piece run with `--project=<name>` is bounded by its own,
// smaller limit. `--workers` (every form the runner accepts) and `--repeat-each` are counted; an interactive run (--debug, --ui, --headed), a workers value that is not a whole number, `--trace` other than off and PWDEBUG get the ceiling instead of the derived limit. It is still a bound: a hang is ended,
// and when the derived limit of the default shape passes the ceiling the tier REFUSES TO START and says it has outgrown one run and must be sharded (per project; README, "The time limit").
// The environment (E2E_GLOBAL_TIMEOUT_MS) may only LOWER the limit. A test worker loads this file too and needs no limit (only the main process judges it): it gets the ceiling.
// What was applied is written next to the manifest (applied-limit.json), so the suite can assert, per piece, that the config's own wiring applied the derived limit.
let globalTimeout = CEILING_MS;
if (process.env['TEST_WORKER_INDEX'] === undefined) {
  const names = PROJECT_DEFS.map((p) => p.name);
  try {
    const plan = planFor(readManifest().length, names, SPEC_PROJECTS, process.argv.slice(2), process.env['E2E_GLOBAL_TIMEOUT_MS'], process.env['PWDEBUG']);
    globalTimeout = plan.ms;
    const out = `${dirname(MANIFEST_PATH)}/applied-limit.json`;
    mkdirSync(dirname(out), { recursive: true });
    writeFileSync(out, `${JSON.stringify({ ms: plan.ms, derivedMs: plan.derivedMs, tests: plan.tests, selected: plan.selected, mode: plan.mode, why: plan.why })}\n`);
  } catch (e) {
    throw new Error(`the browser test tier refused to start: ${e instanceof Error ? e.message : String(e)}`, { cause: e });
  }
}

export default defineConfig({
  testDir: 'e2e',
  testMatch: '**/*.spec.ts',
  forbidOnly: true,
  retries: 0,
  failOnFlakyTests: true,
  fullyParallel: true,
  workers: WORKERS,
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
