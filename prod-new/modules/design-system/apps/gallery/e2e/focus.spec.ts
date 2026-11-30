import { settled, test } from './support/fixtures.ts';
import { judge } from './support/judge.ts';
import { readManifest } from './support/manifest.ts';
import { openRow } from './support/open.ts';
import { focusedControl, focusPlan, focusStop, judgeRing, selectedBase } from './support/probes.ts';

// FOCUS RING (WCAG 2.4.7 focus visible, 1.4.11 non-text contrast). For every row, the Tab key walks every keyboard stop; at each one the
// control (or its label or parent, where the native control is drawn by a sibling) must show an outline or box shadow that APPEARS on focus,
// is visible, has width and area, and has contrast >= 3:1 against the surface it lies on (computed here from the two computed colours).
// A RADIO GROUP is ONE Tab stop (HTML standard, radio button group; ARIA Authoring Practices, radio group), so Tab alone would judge one radio of
// three. After Tab lands in a group (on the checked radio, or the first when none is checked) the walk presses ArrowDown through EVERY enabled radio
// of the group and judges each one the same way, then once more to come back to the landing radio (the arrow key wraps), so the selection ends where
// Tab found it ONLY when a radio of the group was checked at the start (with none checked, the wrap back to the first radio selects it: the first radio stays checked), and Tab
// continues from there to the next stop. A radio is judged against the SAME selection without keyboard focus: `selectedBase` takes that state from the real key press (blur, two
// frames, read, focus back), so a style the component paints for the selection (a class set on change, not only `:checked`) is in the base and only focus is the difference. ArrowDown, not ArrowRight: under right-to-left text the
// left and right arrows swap, the block-direction keys never do. The walk also checks that each press landed on the radio the plan expects (a
// disabled radio skipped, no radio visited twice), so a group whose arrow keys are broken does not pass by judging the same radio again.
// Runs in the light and in the dark scheme: the contrast depends on the palette.
for (const row of readManifest()) {
  test(`${row.component}: ${row.id} focus ring`, async ({ page }) => {
    await openRow(page, row);
    await settled(page, 'row');
    const plan = await focusPlan(page);
    const problems: string[] = [];
    const best: string[] = [];
    let judged = 0;
    for (const stop of plan) {
      await page.keyboard.press('Tab');
      const baseProblem = await selectedBase(page);
      if (baseProblem !== null) problems.push(`radio 1 of ${stop.walk.length}: ${baseProblem}`);
      const first = judgeRing(await focusStop(page));
      judged++;
      problems.push(...first.problems);
      best.push(first.best);
      const walk = stop.walk;
      if (walk.length < 2) continue;
      const landed = await focusedControl(page);
      if (landed !== walk[0]) {
        problems.push(`radio group of ${walk.length}: Tab landed on control ${landed}, expected control ${walk[0] ?? -1} (the checked radio, or the first)`);
        continue;
      }
      for (let k = 1; k <= walk.length; k++) {
        await page.keyboard.press('ArrowDown');
        const at = await focusedControl(page);
        const back = k === walk.length;
        const want = walk[back ? 0 : k];
        if (at !== want) {
          problems.push(`radio group of ${walk.length}: ArrowDown ${k} landed on control ${at}, expected control ${want ?? -1}`);
          break;
        }
        if (back) break;
        const stuck = await selectedBase(page);
        if (stuck !== null) problems.push(`radio ${k + 1} of ${walk.length} reached by ArrowDown: ${stuck}`);
        const v = judgeRing(await focusStop(page));
        judged++;
        problems.push(...v.problems.map((p) => `radio ${k + 1} of ${walk.length} reached by ArrowDown: ${p}`));
        best.push(v.best);
      }
    }
    const known = judge('focus', row.component, row.id, problems, undefined, test.info().project.name);
    test.info().annotations.push({ type: 'focus-stops', description: `${plan.length} stops, ${judged} controls judged${best.length > 0 ? `: ${best.join(' | ')}` : ''}` });
    for (const k of known) test.info().annotations.push({ type: 'known-failure', description: `${k.reason}; measured: ${problems.join(' | ')}` });
  });
}
