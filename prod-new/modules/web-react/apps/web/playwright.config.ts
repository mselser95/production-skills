import { defineConfig } from '@playwright/test';
import { API_ORIGIN, APP_ORIGIN, APP_PORT, HOST, NOKEY_PORT } from './e2e/support/constants.ts';

// The browser test tier: ONE engine (chromium) in three viewport classes. It tests the PRODUCTION build, served by the bundler's
// own `vite preview` (a static file server for checking a build locally: NOT for production use), against a fake API that replays
// the api-client's recorded fixtures. Ports are fixed (constants.ts) and `reuseExistingServer` is false: a stale server of an older
// build can never be the thing under test. The `NOKEY` build has no API address on purpose (flow F6).
const widths = { narrow: 360, medium: 768, wide: 1280 } as const;

export default defineConfig({
  testDir: 'e2e',
  testMatch: '**/*.spec.ts',
  forbidOnly: true,
  retries: 0,
  failOnFlakyTests: true,
  fullyParallel: true,
  workers: 2,
  reporter: [['line'], ['json', { outputFile: '.e2e-report/results.json' }]],
  outputDir: '.e2e-report/artifacts',
  use: { baseURL: APP_ORIGIN, trace: 'retain-on-failure' },
  projects: Object.entries(widths).map(([name, width]) => ({
    name,
    use: { browserName: 'chromium' as const, viewport: { width, height: 800 } },
  })),
  webServer: [
    {
      command: 'node e2e/support/fake-api.ts',
      url: `${API_ORIGIN}/_health`,
      reuseExistingServer: false,
      timeout: 30_000,
    },
    {
      command: `vite build --outDir .e2e-out/main --emptyOutDir && vite preview --outDir .e2e-out/main --host ${HOST} --port ${APP_PORT} --strictPort`,
      url: APP_ORIGIN,
      env: { VITE_API_BASE_URL: API_ORIGIN },
      reuseExistingServer: false,
      timeout: 120_000,
    },
    {
      command: `env -u VITE_API_BASE_URL vite build --outDir .e2e-out/nokey --emptyOutDir && vite preview --outDir .e2e-out/nokey --host ${HOST} --port ${NOKEY_PORT} --strictPort`,
      url: `http://${HOST}:${NOKEY_PORT}`,
      reuseExistingServer: false,
      timeout: 120_000,
    },
  ],
});
