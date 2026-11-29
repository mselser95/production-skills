import { readdirSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { rowUrl } from '../src/routes.ts';
import { expect, settled, test } from './support/fixtures.ts';
import { readManifest } from './support/manifest.ts';

// The index lists every (component, row) the manifest has, as a link to its address; every rows file of the ui package contributes at least one row
// (so a rows file the gallery silently skips fails here); an address that names no row shows the "not a row" page, never a blank one.
const ROWS_DIR = fileURLToPath(new URL('../../../packages/ui/test/rows/', import.meta.url));

test('the index links every discovered row, and every rows file of the package contributes', async ({ page }) => {
  const rows = readManifest();
  await page.goto('/');
  await settled(page, 'index');
  const hrefs = await page.locator('main a[href]').evaluateAll((as) => as.map((a) => a.getAttribute('href')));
  expect([...hrefs].sort()).toEqual(rows.map((r) => rowUrl(r.component, r.id)).sort());
  const files = readdirSync(ROWS_DIR).filter((f) => f.endsWith('.rows.tsx'));
  expect(files.length, `rows files found in ${ROWS_DIR}`).toBeGreaterThan(0);
  for (const f of files) expect(rows.some((r) => r.file === f), `rows file ${f} contributes no row to the gallery`).toBe(true);
});

test('an address that names no row shows the not-a-row page', async ({ page }) => {
  await page.goto('/?c=Nope&row=nothing');
  await expect(page.getByRole('alert')).toContainText('No row Nope/nothing');
  await settled(page, 'index');
});
