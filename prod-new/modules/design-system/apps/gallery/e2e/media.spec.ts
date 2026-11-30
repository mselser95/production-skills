import { settled, test, expect } from './support/fixtures.ts';
import { judge } from './support/judge.ts';
import { readManifest } from './support/manifest.ts';
import { openRow } from './support/open.ts';
import { boundaries, judgeBoundaries, motion } from './support/probes.ts';

// FORCED COLOURS: with the runner's `forced-colors: active` emulation, every control keeps a visible edge (a non-transparent border or outline, or the
// native look of a checkbox; a link whose content is text is drawn by its words, so a visible underline at rest counts too). The state check runs BEFORE the emulation (the scan's colour rules are not about forced mode) and the emulation is
// switched off again before the test ends, so the final state check at teardown sees the normal page.
const rows = readManifest();
for (const row of rows) {
  test(`${row.component}: ${row.id} forced colours`, async ({ page }) => {
    await openRow(page, row);
    await settled(page, 'row');
    await page.emulateMedia({ forcedColors: 'active' });
    const found = await boundaries(page);
    await page.emulateMedia({ forcedColors: 'none' });
    const problems = judgeBoundaries(found);
    const known = judge('forced-colors', row.component, row.id, problems, undefined, test.info().project.name);
    test.info().annotations.push({ type: 'boundaries', description: found.map((b) => `${b.desc}: ${b.boundary ?? 'NONE'}`).join('; ') });
    for (const k of known) test.info().annotations.push({ type: 'known-failure', description: `${k.reason}; measured: ${problems.join(' | ')}` });
  });
}

// REDUCED MOTION: a row that animates (a transition or an animation with a duration > 0 under `prefers-reduced-motion: no-preference`) must have none
// under `reduce`. One test walks every row, because it must also see that SOME row animates (a probe that finds no animation anywhere measures nothing).
test('reduced motion: every row that animates stops animating', async ({ page }) => {
  let animating = 0;
  const failures: string[] = [];
  for (const row of rows) {
    await page.emulateMedia({ reducedMotion: 'no-preference' });
    await openRow(page, row);
    const before = await motion(page);
    if (before.length === 0) continue;
    animating++;
    await page.emulateMedia({ reducedMotion: 'reduce' });
    const after = await motion(page);
    try {
      judge('reduced-motion', row.component, row.id, after.map((a) => `still animates under reduce: ${a}`), undefined, test.info().project.name);
    } catch (e) {
      failures.push(e instanceof Error ? e.message : String(e));
    }
  }
  await page.emulateMedia({ reducedMotion: 'no-preference' });
  await settled(page, 'row');
  expect(failures, 'rows that still animate under prefers-reduced-motion: reduce').toEqual([]);
  expect(animating, 'rows that animate under no-preference (the probe must see some)').toBeGreaterThan(0);
});
