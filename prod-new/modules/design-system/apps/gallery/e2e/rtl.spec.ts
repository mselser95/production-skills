import { settled, test } from './support/fixtures.ts';
import { judge } from './support/judge.ts';
import { readManifest } from './support/manifest.ts';
import { openRow } from './support/open.ts';
import { geometry, judgeDirection } from './support/probes.ts';

// RIGHT-TO-LEFT. Each row is opened under `dir=ltr` and under `dir=rtl`, and the two are compared by bounding rectangles: a switch's thumb sits
// toward the opposite edge of its track (and its native control still lies over the track), a checkbox's and a switch's label is on the
// control's end side, a field's label is on the start side. The state check (overflow, scan, guards) runs on the rtl page too.
for (const row of readManifest()) {
  test(`${row.component}: ${row.id} (rtl)`, async ({ page }) => {
    await openRow(page, row, 'ltr');
    const ltr = await geometry(page);
    await openRow(page, row, 'rtl');
    await settled(page, 'row');
    const rtl = await geometry(page);
    if (ltr === null || rtl === null) {
      test.info().annotations.push({ type: 'direction', description: 'no control in the row: only the state check applies' });
      return;
    }
    const problems = judgeDirection(ltr, rtl);
    const known = judge('rtl', row.component, row.id, problems, undefined, test.info().project.name);
    for (const k of known) test.info().annotations.push({ type: 'known-failure', description: `${k.reason}; measured: ${problems.join(' | ')}` });
  });
}
