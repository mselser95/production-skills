import { settled, test } from './support/fixtures.ts';
import { readManifest } from './support/manifest.ts';
import { openRow } from './support/open.ts';

// One test per (component, row), in every project (three widths, light; narrow, dark): the shared state check, which is the overflow check,
// the accessibility scan (and, at teardown, both again) plus the console and request guards. The rows are the ones the app discovers.
for (const row of readManifest()) {
  test(`${row.component}: ${row.id} (ltr)`, async ({ page }) => {
    await openRow(page, row);
    await settled(page, 'row');
  });
}
