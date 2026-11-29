import { settled, test } from './support/fixtures.ts';
import { judge } from './support/judge.ts';
import { readManifest } from './support/manifest.ts';
import { openRow } from './support/open.ts';
import { clickTargets, judgeTargets } from './support/probes.ts';

// TARGET SIZE (WCAG 2.5.8): the element that receives the click on every enabled Checkbox, Switch and Button measures at least 24 x 24 CSS px.
// "The element that receives the click" is found with elementFromPoint at the control's centre; where the control sits inside a label,
// the label is the target. A disabled control is an inactive target and is exempt.
const COMPONENTS = ['Button', 'Checkbox', 'Switch'];
for (const row of readManifest().filter((r) => COMPONENTS.includes(r.component))) {
  test(`${row.component}: ${row.id} target size`, async ({ page }) => {
    await openRow(page, row);
    await settled(page, 'row');
    const targets = await clickTargets(page);
    const problems = judgeTargets(targets);
    const known = judge('target-size', row.component, row.id, problems, undefined, test.info().project.name);
    test.info().annotations.push({ type: 'targets', description: targets.map((t) => `${t.desc} -> ${t.receiver} ${t.width.toFixed(1)}x${t.height.toFixed(1)}`).join('; ') });
    for (const k of known) test.info().annotations.push({ type: 'known-failure', description: `${k.reason}; measured: ${problems.join(' | ')}` });
  });
}
