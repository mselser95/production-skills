import { built, MODES } from '@ds-scope/tokens';
import { pageUrl } from '../src/routes.ts';
import { EXPECTED_CONSOLE_ERROR, expect, settled, test } from './support/fixtures.ts';
import { readPages } from './support/manifest.ts';
import type { ManifestPage } from './support/manifest.ts';

// The docs site, over the PRODUCTION build. The pages come from the manifest (scripts/manifest.ts, which fails when the registry and the page lists differ), never from a list
// in this file. The first test visits EVERY page; the rest are the interactions the unit tests (static markup) cannot reach: a sort click, a failed submit, the lazy README, a README
// that fails to load, forced colours, and the token count. The fixture fails each test on a console error or a request that leaves the origin; `settled` runs the accessibility scan.

const pages = readPages();
const open = async (page: Parameters<typeof settled>[0], p: Pick<ManifestPage, 'section' | 'slug'>): Promise<void> => {
  await page.goto(pageUrl(p.section, p.slug));
  await expect(page.locator('main h1')).toHaveCount(1);
  await expect(page.getByText('Loading', { exact: true })).toHaveCount(0);
};

test('every registered docs page loads, has one h1, a working skip link and its nav entry marked current', async ({ page }) => {
  const bad: string[] = [];
  for (const p of pages) {
    const id = `${p.section}/${p.slug}`;
    await open(page, p);
    const h1 = await page.locator('h1').allTextContents();
    if (h1.length !== 1 || h1[0] !== p.title) bad.push(`${id}: h1 ${JSON.stringify(h1)}, expected one ${JSON.stringify(p.title)}`);
    const current = await page.locator('nav[aria-label="Documentation"] a[aria-current="page"]').evaluateAll((as) => as.map((a) => a.getAttribute('href')));
    if (current.length !== 1 || current[0] !== pageUrl(p.section, p.slug)) bad.push(`${id}: aria-current on ${JSON.stringify(current)}`);
    await page.getByRole('link', { name: 'Skip to content' }).focus();
    await page.keyboard.press('Enter');
    const landed = await page.evaluate(() => `${location.hash}|${document.activeElement?.id ?? ''}`);
    if (landed !== '#docs-main|docs-main') bad.push(`${id}: the skip link landed on ${landed}`);
    await settled(page, 'index');
  }
  expect(bad).toEqual([]);
  expect(pages.length).toBeGreaterThan(3);
});

test('the docs navigation and the manifest list the same pages', async ({ page }) => {
  await page.goto(pageUrl('foundations', 'overview'));
  const hrefs = await page.locator('nav[aria-label="Documentation"] ul a').evaluateAll((as) => as.map((a) => a.getAttribute('href')));
  expect([...hrefs].sort()).toEqual(pages.map((p) => pageUrl(p.section, p.slug)).sort());
  await settled(page, 'index');
});

test('a DataList sort click changes aria-sort and paging shows the other rows', async ({ page }) => {
  await page.goto(pageUrl('patterns', 'data-list'));
  const header = page.getByRole('columnheader', { name: 'Customer' });
  await expect(header).not.toHaveAttribute('aria-sort', /.+/);
  const firstCell = page.locator('table').first().locator('tbody tr').first().locator('th, td').first();
  await expect(firstCell).toHaveText('Ada');
  await header.getByRole('button').click();
  await expect(header).toHaveAttribute('aria-sort', 'ascending');
  await expect(firstCell).toHaveText('Ada');
  await header.getByRole('button').click();
  await expect(header).toHaveAttribute('aria-sort', 'descending');
  await expect(firstCell).toHaveText('Grace');
  await page.getByRole('navigation', { name: 'Orders pages' }).getByRole('button', { name: /next/i }).click();
  await expect(firstCell).toHaveText('Barbara');
  await settled(page, 'index');
});

test('a failed Form submit moves the focus to the error summary', async ({ page }) => {
  await page.goto(pageUrl('patterns', 'form'));
  await page.getByRole('form', { name: 'Create account' }).getByRole('button', { name: 'Create account' }).click();
  const summary = page.getByRole('group', { name: /problems?$/ });
  await expect(summary).toBeVisible();
  await expect(summary).toBeFocused();
  await settled(page, 'index');
});

test('a component page shows its README text after the lazy load', async ({ page }) => {
  await open(page, { section: 'components', slug: 'badge' });
  await expect(page.getByText('A small status label')).toBeVisible();
  await expect(page.getByRole('alert')).toHaveCount(0);
  await settled(page, 'index');
});

test('a README that fails to load shows the section alert and no blank page', async ({ page }, testInfo) => {
  testInfo.annotations.push({ type: EXPECTED_CONSOLE_ERROR, description: 'forced README failure' });
  // The README chunk is answered with a module that throws: the dynamic import rejects, as a failed load does, without a failed-request console line.
  await page.route(/\/assets\/README-[^/]*\.js$/, (route) => route.fulfill({ status: 200, contentType: 'text/javascript', body: 'throw new Error("forced README failure");' }));
  await page.goto(pageUrl('components', 'badge'));
  await expect(page.getByRole('alert')).toContainText('Component Badge: the page could not be shown');
  await expect(page.locator('main h1')).toHaveText('Badge');
  await settled(page, 'index');
});

test('forced colours: a docs page still shows its heading and navigation', async ({ page }) => {
  await page.emulateMedia({ forcedColors: 'active' });
  await page.goto(pageUrl('foundations', 'color'));
  await expect(page.locator('main h1')).toBeVisible();
  await expect(page.getByRole('navigation', { name: 'Documentation' })).toBeVisible();
  expect(await page.evaluate(() => matchMedia('(forced-colors: active)').matches)).toBe(true);
  await settled(page, 'index');
  // The DataTable sort arrow is a graphic painted with currentColor: under forced colours it resolves to a system colour and keeps a box.
  await page.goto(pageUrl('components', 'datatable'));
  const arrow = page.locator('th[aria-sort] .ds-data-table__arrow path').first();
  await expect(arrow).toBeAttached();
  expect(await arrow.evaluate((el) => getComputedStyle(el).fill)).toMatch(/^(rgb|color)\(/);
  expect(await arrow.evaluate((el) => getComputedStyle(el).fill)).not.toBe('rgba(0, 0, 0, 0)');
  const box = await page.locator('th[aria-sort] .ds-data-table__arrow').first().boundingBox();
  expect(box?.width ?? 0).toBeGreaterThan(0);
  await settled(page, 'index');
});

test('the Pagination chevron mirrors in right-to-left text and a nested left-to-right region turns it back', async ({ page }) => {
  await page.goto(pageUrl('components', 'pagination'));
  // The shape shown for a control: the path whose display is not none.
  const next = 'M2 1l5 5-5 5';
  const previous = 'M6 1 1 6l5 5';
  const pick = (control: number): Promise<string> =>
    page.locator('.ds-pagination__chevron').nth(control).evaluate((svg) => Array.from(svg.querySelectorAll('path')).filter((p) => getComputedStyle(p).display !== 'none').map((p) => p.getAttribute('d')).join('|'));
  expect(await pick(1)).toBe(next);
  await page.evaluate(() => document.documentElement.setAttribute('dir', 'rtl'));
  expect(await pick(1)).toBe(previous);
  await page.evaluate(() => document.querySelector('.docs-example')?.setAttribute('dir', 'ltr'));
  expect(await pick(1)).toBe(next);
  await settled(page, 'index');
});

test('the Tokens page lists one row per token', async ({ page }) => {
  await page.goto(pageUrl('foundations', 'tokens'));
  const expected = Object.keys(built.shared).length + MODES.reduce((n, m) => n + Object.keys(built.themes[m]).length, 0);
  expect(expected).toBeGreaterThan(0);
  await expect(page.locator('main tbody tr')).toHaveCount(expected);
  await settled(page, 'index');
});
