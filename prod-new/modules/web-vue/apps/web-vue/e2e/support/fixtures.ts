import { randomUUID } from 'node:crypto';
import { expect, test as base } from '@playwright/test';
import type { Browser, Page } from '@playwright/test';
import { API_ORIGIN, APP_ORIGIN, NOKEY_ORIGIN, STATES } from './constants.ts';
import type { StateLabel } from './constants.ts';
import { assertAccessible } from './a11y.ts';
import { GUARD_ANNOTATION } from './guard-policy.ts';
import { assertNoOverflow } from './overflow.ts';
import type { ServedEntry, Step } from './protocol.ts';

// The ONE shared fixture of the flow specs: every spec imports `test` from here, and the `page` it receives is already guarded.
// Teardown fails the test when (a) a console error or a page error was seen on ANY page of the test's browser context (except the
// browser's own "Failed to load resource" line, at most once per failing answer the fake API really sent), (b) a request left the two
// local origins (the app's own origin comes from the project's `baseURL`, which must be one of the pinned origins of constants.ts: it is
// not an option a spec can widen), (c) no state was checked with `settled(page, label)` (each call runs assertNoOverflow and the accessibility scan, a11y.ts), or the fake
// API was asked for a route the app should not use, or (d) the test skipped itself. Teardown also runs assertNoOverflow and the scan ONCE MORE as the
// FINAL state on every page of the context that is still open, so a change made after the last `settled`, or on a second page opened
// with `context.newPage()`, is checked too; the event lists are read at teardown, so they cover every event up to the end of the test.
// The handshake: THIS `page` fixture annotates the test (GUARD_ANNOTATION) just before it hands the page over, so the mark proves the
// guarded page itself ran (a spec that overrides `page` with its own `test.extend` never gets it). `guard` is an AUTO fixture that only
// requests `page`: a test that never names `page` still gets the guarded one, and then fails for having checked no state.
// guard-reporter.ts fails the run for a test without the mark, and preflight.ts refuses a direct runner import before the run starts.
// `browser.newContext()` / `browser.newPage()` would open a page OUTSIDE the context the guard watches, so the `browser` fixture refuses
// both while a test runs. NOT covered (a deliberate adversary, not a mistake): `playwright.chromium.launch()`, or a context made and
// closed before teardown through any other route.

export interface Api {
  readonly id: string;
  /** Script this test's answers: request N gets step N, the last step repeats. */
  script(...steps: Step[]): Promise<void>;
  served(): Promise<ServedEntry[]>;
}

const settledLabels = new WeakMap<Page, string[]>();

/** The bound of the ONE wait the guarded `goto` adds (the app's first render after a cold start on a loaded machine); no other bound of a test changes. */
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
    throw new Error(`state "${label}" at ${page.viewportSize()?.width ?? '?'} px: ${e instanceof Error ? e.message : String(e)}`, { cause: e });
  }
}

const PINNED_APP_ORIGINS: readonly string[] = [APP_ORIGIN, NOKEY_ORIGIN];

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

const RESOURCE_LINE = /^Failed to load resource: /;

export const test = base.extend<{ api: Api; guard: void }, { browser: Browser }>({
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
  // A worker fixture: the runner's own `browser`, but `newContext` / `newPage` are refused while a guarded test runs (the context the
  // runner made for the test exists before the test starts; the guarded page fixture arms the refusal after that).
  browser: [
    async ({ browser }, use) => {
      await use(guardBrowser(browser));
    },
    { scope: 'worker' },
  ],
  page: async ({ page, context, api, baseURL }, use, testInfo) => {
    const app = new URL(baseURL ?? 'http://invalid.invalid').origin;
    if (!PINNED_APP_ORIGINS.includes(app)) {
      throw new Error(`baseURL ${baseURL ?? '(none)'} is not one of the pinned local app origins (${PINNED_APP_ORIGINS.join(', ')}): the origins a flow test may reach come from constants.ts only`);
    }
    const consoleErrors: string[] = [];
    const pageErrors: string[] = [];
    const urls: string[] = [];
    // Context-level events: they reach every page of the context, including one opened later with `context.newPage()` or by a popup.
    context.on('console', (m) => {
      if (m.type() === 'error') consoleErrors.push(m.text());
    });
    context.on('weberror', (w) => pageErrors.push(w.error().message));
    context.on('request', (r) => urls.push(r.url()));
    // Same request, same network: only the PATH gains this test's session prefix so the fake API can tell tests apart.
    await context.route(`${API_ORIGIN}/**`, (route) => {
      const u = new URL(route.request().url());
      return route.continue({ url: `${API_ORIGIN}/t/${api.id}${u.pathname}${u.search}` });
    });
    // The first render: a navigation to one of the app's own origins resolves at the load event, and a test's first assertion then waits on the runner's default 5 s for the
    // app to mount, call the fake API and draw its answer. On a loaded machine the cold start (the first parse of the bundle, the first page of a fresh browser) alone can eat that.
    // So the guarded `goto` also waits, with its own generous bound (FIRST_RENDER_MS), until the app has put something into #root (every state does: the answer, the error view, the
    // startup error, the loading text). It checks nothing about WHAT was drawn and changes no bound a test has. A page that never renders fails HERE, when the bound runs out, not at the test's
    // own assertion; and an app that takes up to that bound to draw anything now passes, so this tier no longer notices a slow first render (it never promised a render time).
    const goto = page.goto.bind(page);
    page.goto = async (url: string, options?: Parameters<Page['goto']>[1]) => {
      const response = await goto(url, options);
      if (PINNED_APP_ORIGINS.includes(new URL(page.url()).origin)) await page.locator('#root > *').first().waitFor({ state: 'attached', timeout: FIRST_RENDER_MS });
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
      throw new Error(`skips are not allowed in flow tests: "${testInfo.title}" skipped itself (test.skip / test.fixme in its body); a flow test runs or it is deleted`);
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
    const served = await api.served();
    const failures = served.filter((s) => s.status === null || s.status >= 400).length;
    const resource = consoleErrors.filter((t) => RESOURCE_LINE.test(t));
    const other = consoleErrors.filter((t) => !RESOURCE_LINE.test(t));
    expect(other, 'console errors').toEqual([]);
    expect(pageErrors, 'uncaught page errors').toEqual([]);
    const allowed = new Set([app, API_ORIGIN]);
    const foreign = urls.filter((u) => {
      const p = new URL(u);
      return !['data:', 'blob:', 'about:'].includes(p.protocol) && !allowed.has(p.origin);
    });
    expect(foreign, 'requests that left the two local origins').toEqual([]);
    expect(resource.length, `"Failed to load resource" lines (${failures} failing answers were sent)`).toBeLessThanOrEqual(failures);
    expect(served.filter((s) => s.kind === 'unexpected-route'), 'routes the fake API does not know').toEqual([]);
    expect(settledLabels.get(page) ?? [], 'states checked with settled(page, label): a flow test must drive the guarded page and call settled on each state it reaches').not.toEqual([]);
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
