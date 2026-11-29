import { randomUUID } from 'node:crypto';
import { expect, test as base } from '@playwright/test';
import type { Page } from '@playwright/test';
import { API_ORIGIN, APP_ORIGIN } from './constants.ts';
import { GUARD_ANNOTATION } from './guard-policy.ts';
import { assertNoOverflow } from './overflow.ts';
import type { ServedEntry, Step } from './protocol.ts';

// The ONE shared fixture of the flow specs: every spec imports `test` from here, and the `page` it receives is already guarded.
// Teardown fails the test when (a) a console error or a page error was seen (except the browser's own "Failed to load resource" line,
// at most once per failing answer the fake API really sent), (b) a request left the two local origins, (c) no state was
// checked with `settled(page, label)` (each call runs assertNoOverflow), or the fake API was asked for a route the app should not use.
// Teardown also runs assertNoOverflow ONCE MORE as the FINAL state, so a change made after the last `settled` is checked too; the
// console, page-error and request lists are read at teardown, so they cover every event up to the end of the test.
// `page` is an AUTO fixture that annotates the test (GUARD_ANNOTATION): guard-reporter.ts fails the run for a test that never had it
// (one that used the runner's own `test`), and preflight.ts refuses such an import before the run starts.

export interface Api {
  readonly id: string;
  /** Script this test's answers: request N gets step N, the last step repeats. */
  script(...steps: Step[]): Promise<void>;
  served(): Promise<ServedEntry[]>;
}

const settledLabels = new WeakMap<Page, string[]>();

/** The state the page is in is final for a moment: run the overflow check on it and record that a state was checked. */
export async function settled(page: Page, label: string): Promise<void> {
  const labels = settledLabels.get(page) ?? [];
  labels.push(label);
  settledLabels.set(page, labels);
  try {
    await assertNoOverflow(page);
  } catch (e) {
    throw new Error(`state "${label}" at ${page.viewportSize()?.width ?? '?'} px: ${e instanceof Error ? e.message : String(e)}`, { cause: e });
  }
}

const RESOURCE_LINE = /^Failed to load resource: /;

export const test = base.extend<{ appOrigin: string; api: Api; guard: void }>({
  appOrigin: [APP_ORIGIN, { option: true }],
  api: async ({}, use) => {
    const id = randomUUID();
    const api: Api = {
      id,
      script: async (...steps) => {
        const res = await fetch(`${API_ORIGIN}/_control/${id}`, { method: 'PUT', body: JSON.stringify(steps) });
        if (res.status !== 204) throw new Error(`fake API refused the script: ${res.status}`);
      },
      served: async () => {
        const res = await fetch(`${API_ORIGIN}/_control/${id}`);
        return (await res.json()) as ServedEntry[];
      },
    };
    await api.script({ kind: 'drop' });
    await use(api);
  },
  page: async ({ page, api, appOrigin }, use, testInfo) => {
    const consoleErrors: string[] = [];
    const pageErrors: string[] = [];
    const urls: string[] = [];
    page.on('console', (m) => {
      if (m.type() === 'error') consoleErrors.push(m.text());
    });
    page.on('pageerror', (e) => pageErrors.push(e.message));
    page.on('request', (r) => urls.push(r.url()));
    // Same request, same network: only the PATH gains this test's session prefix so the fake API can tell tests apart.
    await page.route(`${API_ORIGIN}/**`, (route) => {
      const u = new URL(route.request().url());
      return route.continue({ url: `${API_ORIGIN}/t/${api.id}${u.pathname}${u.search}` });
    });
    await use(page);
    if (testInfo.status !== testInfo.expectedStatus) return;

    if (!page.isClosed()) {
      try {
        await assertNoOverflow(page);
      } catch (e) {
        throw new Error(`final state at ${page.viewportSize()?.width ?? '?'} px (after the last settled): ${e instanceof Error ? e.message : String(e)}`, { cause: e });
      }
    }
    const served = await api.served();
    const failures = served.filter((s) => s.status === null || s.status >= 400).length;
    const resource = consoleErrors.filter((t) => RESOURCE_LINE.test(t));
    const other = consoleErrors.filter((t) => !RESOURCE_LINE.test(t));
    expect(other, 'console errors').toEqual([]);
    expect(pageErrors, 'uncaught page errors').toEqual([]);
    const allowed = new Set([appOrigin, API_ORIGIN]);
    const foreign = urls.filter((u) => {
      const p = new URL(u);
      return !['data:', 'blob:', 'about:'].includes(p.protocol) && !allowed.has(p.origin);
    });
    expect(foreign, 'requests that left the two local origins').toEqual([]);
    expect(resource.length, `"Failed to load resource" lines (${failures} failing answers were sent)`).toBeLessThanOrEqual(failures);
    expect(served.filter((s) => s.kind === 'unexpected-route'), 'routes the fake API does not know').toEqual([]);
    expect(settledLabels.get(page) ?? [], 'states checked with settled(page, label)').not.toEqual([]);
  },
  // AUTO: runs for every test of this `test`, so the guarded `page` exists even when the spec never names it, and the annotation is the handshake.
  guard: [
    async ({ page: _page }, use, testInfo) => {
      testInfo.annotations.push({ type: GUARD_ANNOTATION, description: 'page' });
      await use();
    },
    { auto: true },
  ],
});

export { expect };
