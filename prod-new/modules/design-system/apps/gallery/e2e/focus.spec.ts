import { settled, test } from './support/fixtures.ts';
import { judge } from './support/judge.ts';
import { readManifest } from './support/manifest.ts';
import { openRow } from './support/open.ts';
import { focusPlan, focusStop, judgeRing } from './support/probes.ts';

// FOCUS RING (WCAG 2.4.7 focus visible, 1.4.11 non-text contrast). For every row, the Tab key walks every keyboard stop; at each one the
// control (or its label or parent, where the native control is drawn by a sibling) must show an outline or box shadow that APPEARS on focus,
// is visible, has width and area, and has contrast >= 3:1 against the surface it lies on (computed here from the two computed colours).
// Runs in the light and in the dark scheme: the contrast depends on the palette.
for (const row of readManifest()) {
  test(`${row.component}: ${row.id} focus ring`, async ({ page }) => {
    await openRow(page, row);
    await settled(page, 'row');
    const stops = await focusPlan(page);
    const problems: string[] = [];
    const best: string[] = [];
    for (let i = 0; i < stops; i++) {
      await page.keyboard.press('Tab');
      const v = judgeRing(await focusStop(page));
      problems.push(...v.problems);
      best.push(v.best);
    }
    const known = judge('focus', row.component, row.id, problems, undefined, test.info().project.name);
    test.info().annotations.push({ type: 'focus-stops', description: `${stops}${best.length > 0 ? `: ${best.join(' | ')}` : ''}` });
    for (const k of known) test.info().annotations.push({ type: 'known-failure', description: `${k.reason}; measured: ${problems.join(' | ')}` });
  });
}
