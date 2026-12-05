import { expect, test as base } from '@playwright/test';
import type { Browser, Page } from '@playwright/test';
import { APP_ORIGIN, STATES } from './constants.ts';
import type { StateLabel } from './constants.ts';
import { assertAccessible } from './a11y.ts';
import { GUARD_ANNOTATION } from './guard-policy.ts';
import { consoleProblems } from './console-allowance.ts';
import { assertNoOverflow } from './overflow.ts';

// The ONE shared fixture of the specs: every spec imports `test` from here, and the `page` it receives is already guarded. It is the web app's
// fixture (apps/web/e2e/support/fixtures.ts) without the fake API: the gallery calls no API. The guard part is the same, and the suite
// `scripts/tests/ds-gallery-selftest.sh` pins the hash of the web file, so a change to the guard there turns THAT suite red until it is ported here.
// Teardown fails the test when (a) a console error or a page error was seen on ANY page of the test's browser context, (b) a request left the
// gallery's own origin, (c) no state was checked with `settled(page, label)` (each call runs assertNoOverflow and the accessibility scan), or
// (d) the test skipped itself. Teardown also runs assertNoOverflow and the scan ONCE MORE on every page of the context still open.
// The handshake (GUARD_ANNOTATION) and the refusal of `browser.newContext()` / `browser.newPage()` are the web fixture's, unchanged.

/** The annotation type with which one test names the console error it forces on purpose. */
export const EXPECTED_CONSOLE_ERROR = 'expected-console-error';

const settledLabels = new WeakMap<Page, string[]>();

/** The bound of the ONE wait the guarded `goto` adds (the first render after a cold start on a loaded machine). */
const FIRST_RENDER_MS = 30_000;

/** The state the page is in is final for a moment: run the overflow check and the accessibility scan on it and record that a state was checked. */
export async function settled(page: Page, label: StateLabel): Promise<void> {
  if (!(STATES as readonly string[]).includes(label)) throw new Error(`settled: unknown state ${JSON.stringify(label)}; valid states: ${STATES.join(', ')} (e2e/support/constants.ts)`);
  const labels = settledLabels.get(page) ?? [];
  labels.push(label);
  settledLabels.set(page, labels);
  try {
    await assertNoOverflow(page);
    await assertAccessible(page, label, { state: label, judgeStale: true });
  } catch (e) {
    throw new Error(`state "${label}" at ${page.viewportSize()?.width ?? '?'} px (${page.url().replace(APP_ORIGIN, '')}): ${e instanceof Error ? e.message : String(e)}`, { cause: e });
  }
}

let browserGuardArmed = false;

function guardBrowser(browser: Browser): Browser {
  return new Proxy(browser, {
    get(target, prop) {
      if (browserGuardArmed && (prop === 'newContext' || prop === 'newPage')) {
        return () => {
          throw new Error(`browser.${String(prop)}() opens a page outside the context the guard watches: open a second page with context.newPage() instead`);
        };
      }
      const v = Reflect.get(target, prop, target) as unknown;
      return typeof v === 'function' ? (v as (...a: unknown[]) => unknown).bind(target) : v;
    },
  });
}

export const test = base.extend<{ guard: void }, { browser: Browser }>({
  browser: [
    async ({ browser }, use) => {
      await use(guardBrowser(browser));
    },
    { scope: 'worker' },
  ],
  page: async ({ page, context, baseURL }, use, testInfo) => {
    const app = new URL(baseURL ?? 'http://invalid.invalid').origin;
    if (app !== APP_ORIGIN) throw new Error(`baseURL ${baseURL ?? '(none)'} is not the gallery's pinned local origin (${APP_ORIGIN}): the origin a test may reach comes from constants.ts only`);
    const consoleErrors: string[] = [];
    const pageErrors: string[] = [];
    const urls: string[] = [];
    context.on('console', (m) => {
      if (m.type() === 'error') consoleErrors.push(m.text());
    });
    context.on('weberror', (w) => pageErrors.push(w.error().message));
    context.on('request', (r) => urls.push(r.url()));
    // The first render: the guarded `goto` also waits until the app has put something into #root, with its own generous bound.
    const goto = page.goto.bind(page);
    page.goto = async (url: string, options?: Parameters<Page['goto']>[1]) => {
      const response = await goto(url, options);
      if (new URL(page.url()).origin === APP_ORIGIN) await page.locator('#root > *').first().waitFor({ state: 'attached', timeout: FIRST_RENDER_MS });
      return response;
    };
    testInfo.annotations.push({ type: GUARD_ANNOTATION, description: 'page' });
    browserGuardArmed = true;
    try {
      await use(page);
    } finally {
      browserGuardArmed = false;
    }
    if (testInfo.status === 'skipped' || testInfo.expectedStatus === 'skipped') {
      throw new Error(`skips are not allowed: "${testInfo.title}" skipped itself (test.skip / test.fixme in its body); a test runs or it is deleted`);
    }
    if (testInfo.status !== testInfo.expectedStatus) return;

    for (const p of context.pages()) {
      if (p.isClosed()) continue;
      try {
        await assertNoOverflow(p);
        await assertAccessible(p, 'final', { state: settledLabels.get(p)?.at(-1), judgeStale: false, skipBlank: true });
      } catch (e) {
        throw new Error(`final state of ${p === page ? 'the page' : `a second page (${p.url()})`} at ${p.viewportSize()?.width ?? '?'} px (after the last settled): ${e instanceof Error ? e.message : String(e)}`, { cause: e });
      }
    }
    // A test that FORCES a failure names the one console message it expects, as an annotation (`expected-console-error`, the message text). Each annotation lets through EXACTLY ONE
    // matching message and the test fails when none happened (the failure the test forces did not occur) or when a second one did; nothing else is let through, and no test gets it by default.
    expect(consoleProblems(consoleErrors, testInfo.annotations.filter((n) => n.type === EXPECTED_CONSOLE_ERROR).map((n) => n.description ?? '')), 'console errors').toEqual([]);
    expect(pageErrors, 'uncaught page errors').toEqual([]);
    const foreign = urls.filter((u) => {
      const p = new URL(u);
      return !['data:', 'blob:', 'about:'].includes(p.protocol) && p.origin !== APP_ORIGIN;
    });
    expect(foreign, 'requests that left the gallery origin').toEqual([]);
    expect(settledLabels.get(page) ?? [], 'states checked with settled(page, label): a test must drive the guarded page and call settled on each state it reaches').not.toEqual([]);
  },
  // AUTO: runs for every test of this `test` and only requests `page`, so the guarded `page` exists even when the spec never names it.
  guard: [
    async ({ page: _page }, use) => {
      await use();
    },
    { auto: true },
  ],
});

export { expect };
