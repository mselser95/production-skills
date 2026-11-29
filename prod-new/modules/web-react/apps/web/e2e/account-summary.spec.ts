// provenance: candidate; ttl: 2027-06-30; subject: the account summary in a real browser, built for production: the good answer renders the exact formatted balance (F1), a network failure shows the error view and its retry recovers (F2), 404 and 5xx show their own text and only a 5xx offers a retry (F3), a body that breaks the schema shows the "not understood" text and none of the body (F4), loading is visible and announced by one live region (F5), and a build without its API address shows the startup error (F6)
import { API_ORIGIN, NOKEY_ORIGIN } from './support/constants.ts';
import { expect, settled, test } from './support/fixtures.ts';
import { loadRecorded } from './support/recorded.ts';

const region = (page: import('@playwright/test').Page) => page.locator('[aria-live="polite"]');

// Expected texts are written BY HAND here, next to the fixture they belong to: the app's formatter is never called.
// `amount` is asserted against the fixture file so a re-recorded fixture cannot silently make a row stale.
const GOOD = [{ fixture: 'account-get.200', amount: '1234567.8900', currency: 'EUR', name: 'Operating account', balanceText: '€1,234,567.89' }];

async function expectStructure(page: import('@playwright/test').Page): Promise<void> {
  await expect(page.getByRole('main')).toHaveCount(1);
  await expect(page.getByRole('heading', { level: 1 })).toHaveCount(1);
}

test.describe('F1 account summary', () => {
  for (const row of GOOD) {
    test(`${row.fixture} renders the name and the exact balance`, { tag: '@flow:F1' }, async ({ page, api }) => {
      const body = loadRecorded(row.fixture).body as { displayName: string; balance: { amount: string; currency: string } };
      expect(body.balance.amount).toBe(row.amount);
      expect(body.balance.currency).toBe(row.currency);
      expect(body.displayName).toBe(row.name);
      await api.script({ kind: 'fixture', fixture: row.fixture });
      await page.goto('/');
      await expect(page.locator('dl.web-summary dd')).toHaveText([row.name, row.balanceText]);
      await expect(page.getByRole('heading', { level: 1 })).toHaveText('Account summary');
      await expectStructure(page);
      await settled(page, 'ready');
    });
  }
});

test.describe('F2 network failure and retry', () => {
  test('a dropped connection shows the offline view; Tab then Enter on Try again recovers', { tag: '@flow:F2' }, async ({ page, api }) => {
    await api.script({ kind: 'drop' }, { kind: 'fixture', fixture: 'account-get.200' });
    await page.goto('/');
    await expect(page.getByRole('alert')).toContainText('Cannot reach the server');
    await expect(page.getByRole('alert')).toContainText('Check your connection and try again.');
    await expectStructure(page);
    await settled(page, 'offline');
    let reached = false;
    for (let i = 0; i < 6 && !reached; i += 1) {
      await page.keyboard.press('Tab');
      reached = (await page.evaluate(() => document.activeElement?.textContent?.trim())) === 'Try again';
    }
    expect(reached, 'the Try again button is reachable with Tab').toBe(true);
    await page.keyboard.press('Enter');
    await expect(page.locator('dl.web-summary dd')).toHaveText(['Operating account', '€1,234,567.89']);
    await expect(page.getByRole('alert')).toHaveCount(0);
    await settled(page, 'recovered');
    expect((await api.served()).map((s) => s.kind)).toEqual(['drop', 'fixture']);
  });
});

test.describe('F3 http errors', () => {
  test('404 says the account is not found and offers no retry', { tag: '@flow:F3' }, async ({ page, api }) => {
    await api.script({ kind: 'fixture', fixture: 'account-get.404' });
    await page.goto('/');
    await expect(page.getByRole('alert')).toContainText('Account not found');
    await expect(page.getByRole('alert')).toContainText('There is no account with that number.');
    await expect(page.getByRole('button', { name: 'Try again' })).toHaveCount(0);
    await expectStructure(page);
    await settled(page, 'not-found');
    expect(await api.served()).toHaveLength(1);
  });

  test('a 5xx (the recorded 502) says the service is unavailable and offers a retry', { tag: '@flow:F3' }, async ({ page, api }) => {
    await api.script({ kind: 'fixture', fixture: 'account-get.502' });
    await page.goto('/');
    await expect(page.getByRole('alert')).toContainText('The service is not available right now');
    await expect(page.getByRole('alert')).toContainText('This is on our side. Try again in a moment.');
    await expect(page.getByRole('button', { name: 'Try again' })).toHaveCount(1);
    // the gateway's HTML page is never shown
    await expect(page.locator('body')).not.toContainText('Bad Gateway');
    await settled(page, 'server-unavailable');
  });
});

test.describe('F4 answer not understood', () => {
  test('a body that breaks the schema shows the not-understood text and none of the body', { tag: '@flow:F4' }, async ({ page, api }) => {
    await api.script({ kind: 'schema-invalid' });
    await page.goto('/');
    await expect(page.getByRole('alert')).toContainText('The response was not understood');
    await expect(page.getByRole('button', { name: 'Try again' })).toHaveCount(0);
    // Every distinctive piece of the raw body: none may appear anywhere in the document, visible or not.
    const text = await page.evaluate(() => document.body.textContent ?? '');
    const raw = loadRecorded('account-get.200').body as { id: number; displayName: string; balance: { amount: string }; updatedAt: string };
    for (const piece of [raw.displayName, raw.balance.amount, raw.updatedAt, 'displayName', 'updatedAt', '1234567', '1,234']) {
      expect(text, `the page must not contain "${piece}"`).not.toContain(piece);
    }
    await expectStructure(page);
    await settled(page, 'unexpected-data');
  });
});

test.describe('F5 loading and the live region', () => {
  test('loading is visible while the answer is slow, and the same live region announces the account', { tag: '@flow:F5' }, async ({ page, api }) => {
    await api.script({ kind: 'fixture', fixture: 'account-get.200', delayMs: 2000 });
    await page.goto('/');
    const live = region(page);
    await expect(live).toHaveCount(1);
    await expect(live).toHaveAttribute('aria-busy', 'true');
    await expect(live).toHaveText('Loading the account.');
    await settled(page, 'loading');
    const before = await live.elementHandle();
    await expect(live).toContainText('Operating account', { timeout: 10_000 });
    await expect(live).toHaveAttribute('aria-busy', 'false');
    await expect(live).not.toContainText('Loading the account.');
    // one persistent node: a live region that is replaced would not announce the change
    expect(await before?.evaluate((el) => el.isConnected)).toBe(true);
    await settled(page, 'ready');
  });
});

test.describe('F6 startup error', () => {
  test.use({ baseURL: NOKEY_ORIGIN, appOrigin: NOKEY_ORIGIN });
  test('a build without its API address shows the startup error and calls nothing', { tag: '@flow:F6' }, async ({ page, api }) => {
    const apiRequests: string[] = [];
    page.on('request', (r) => {
      if (r.url().startsWith(API_ORIGIN)) apiRequests.push(r.url());
    });
    await page.goto('/');
    await expect(page.getByRole('heading', { level: 1 })).toHaveText('The app cannot start');
    await expect(page.getByRole('alert')).toHaveText('The build has no API address. Set VITE_API_BASE_URL and build again.');
    await expect(page.getByRole('main')).toHaveCount(1);
    await settled(page, 'startup-error');
    expect(apiRequests).toEqual([]);
    expect(await api.served()).toEqual([]);
  });
});
