import { settled, test } from './support/fixtures.ts';
import { judge } from './support/judge.ts';
import type { KnownFailure } from './support/known-failures.ts';
import { readManifest } from './support/manifest.ts';
import { openRow } from './support/open.ts';
import { clickTargets, held, judgeContainment, judgeTargets, notInline } from './support/probes.ts';

// One test per (component, row), in every project (three widths, light; narrow, dark): the shared state check, which is the overflow check,
// the accessibility scan (and, at teardown, both again) plus the console and request guards, and then the two geometry checks that hold at
// every width and in both schemes. The rows are the ones the app discovers, and so are the controls: the checks below read what the row RENDERS.
//
// CONTAINMENT: every visible box of the row lies inside the border box of the element that holds it, on BOTH axes (the overflow check above
// looks at the horizontal axis only). What is not judged is told by what is measured: a box that is not drawn (no size, hidden, transparent), a
// graphic's insides, an axis the holder clips (overflow not visible), and a focus ring or shadow, which is not part of a border box.
//
// TARGET SIZE (WCAG 2.5.8): the element that receives the click on every enabled control the row renders (a button, a link, an input, a select,
// a text area; so every interactive component, with no list of names) measures at least 24 x 24 CSS px. ONE exception, the one WCAG 2.2 SC 2.5.8 defines ("Inline: the target is in a sentence or its size is otherwise constrained by the
// line-height of non-target text"; Understanding SC 2.5.8): an `a[href]` whose own display is inline, that draws text and sits in a block that also holds drawn text of its own
// (outside every control) is judged on a 12 px floor instead; see InlineFacts in support/probes.ts. A link that is inline-block, alone in its block, among links with nothing drawn between them, or icon only is not. "The element that receives the click"
// is found with elementFromPoint at the control's centre, except an inline link, which is measured as its own box; where the control sits inside a label, the label is the target. A disabled control is
// an inactive target and is exempt; a row with no control has nothing to measure.
for (const row of readManifest()) {
  test(`${row.component}: ${row.id} (ltr)`, async ({ page }) => {
    await openRow(page, row);
    await settled(page, 'row');
    const project = test.info().project.name;
    const contained = judgeContainment(await held(page));
    const targets = await clickTargets(page);
    const sized = judgeTargets(targets);
    // Both checks always run and are reported together: a row that fails one must not hide that it fails the other.
    const known: KnownFailure[] = [];
    const refused: string[] = [];
    for (const [check, problems] of [['containment', contained], ['target-size', sized]] as const) {
      try {
        known.push(...judge(check, row.component, row.id, problems, undefined, project));
      } catch (e) {
        refused.push(e instanceof Error ? e.message : String(e));
      }
    }
    test.info().annotations.push({ type: 'targets', description: targets.map((t) => `${t.desc} -> ${t.receiver} ${t.width.toFixed(1)}x${t.height.toFixed(1)}${t.inline !== undefined && t.inline.anchor ? (notInline(t.inline) === null ? ' [exempt: inline in a sentence]' : ` [not exempt: ${notInline(t.inline)}]`) : ''}`).join('; ') });
    for (const k of known) test.info().annotations.push({ type: 'known-failure', description: `${k.reason}; measured: ${[...contained, ...sized].join(' | ')}` });
    if (refused.length > 0) throw new Error(refused.join('\n'));
  });
}
