import type { Page } from '@playwright/test';
import { rowUrl } from '../../src/routes.ts';
import type { Dir } from '../../src/routes.ts';
import type { ManifestRow } from './manifest.ts';

/** Open one row alone on the page; fails when the page shows anything but that row (the "not a row" page would otherwise pass every generic check). */
export async function openRow(page: Page, row: ManifestRow, dir: Dir = 'ltr'): Promise<void> {
  await page.goto(rowUrl(row.component, row.id, dir));
  await page.locator('main[data-gallery-row]').waitFor({ state: 'attached', timeout: 5_000 });
  const got = await page.evaluate(() => document.documentElement.dir);
  if (got !== dir) throw new Error(`the page asked for dir=${dir} shows dir=${got}`);
}
