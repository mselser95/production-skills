import { describe, expect, it } from 'vitest';
import { contrast } from '../e2e/support/contrast.ts';
import { judge, patternFault } from '../e2e/support/judge.ts';
import { KNOWN_FAILURES } from '../e2e/support/known-failures.ts';
import type { KnownFailure } from '../e2e/support/known-failures.ts';
import { INLINE_FLOOR, judgeBoundaries, judgeContainment, judgeDirection, judgeRing, judgeTargets, planStops, underlineVisible } from '../e2e/support/probes.ts';
import type { Box, Boundary, Geometry, Held, InlineFacts, PlanControl, Ring } from '../e2e/support/probes.ts';

const black = { r: 0, g: 0, b: 0, a: 1 };
const white = { r: 255, g: 255, b: 255, a: 1 };

describe('contrast', () => {
  it('computes the WCAG ratio', () => {
    expect(contrast(black, white)).toBeCloseTo(21, 5);
    expect(contrast(white, white)).toBeCloseTo(1, 5);
    expect(contrast({ r: 0x76, g: 0x76, b: 0x76, a: 1 }, white)).toBeCloseTo(4.54, 2);
    expect(contrast({ r: 0, g: 0, b: 0, a: 0.5 }, white)).toBeCloseTo(contrast({ r: 128, g: 128, b: 128, a: 1 }, white), 1);
  });
});

const ring = (over: Partial<Ring> = {}): Ring => ({ kind: 'outline', where: 'input (focused)', width: 2, area: 100, visible: true, changed: true, fg: black, bg: white, ...over });

describe('the focus-ring verdict', () => {
  it('passes a visible, changed, contrasting indicator', () => {
    expect(judgeRing({ desc: 'button', inRow: true, rings: [ring()] }).problems).toEqual([]);
  });
  it.each([
    ['no ring', [] as Ring[], /no visible focus indicator/],
    ['a ring that was already there', [ring({ changed: false })], /no visible focus indicator/],
    ['an invisible ring', [ring({ visible: false })], /no visible focus indicator/],
    ['a ring with no area', [ring({ area: 0 })], /no visible focus indicator/],
    ['a ring of no width', [ring({ width: 0 })], /no visible focus indicator/],
    ['a weak ring', [ring({ fg: { r: 200, g: 200, b: 200, a: 1 } })], /contrast 1\.\d+:1 < 3:1/],
  ])('refuses %s', (_n, rings, why) => {
    expect(judgeRing({ desc: 'button', inRow: true, rings }).problems.join()).toMatch(why);
  });
  it('refuses focus that never landed or left the row', () => {
    expect(judgeRing(null).problems).toHaveLength(1);
    expect(judgeRing({ desc: 'a', inRow: false, rings: [ring()] }).problems).toHaveLength(1);
  });
});

describe('the target-size verdict', () => {
  it('measures the receiver against 24 x 24 and exempts a row with no enabled control', () => {
    expect(judgeTargets([{ desc: 'input', receiver: 'label', width: 24, height: 32 }])).toEqual([]);
    expect(judgeTargets([{ desc: 'input', receiver: 'label', width: 16, height: 32 }])[0]).toMatch(/16\.00 x 32\.00/);
    expect(judgeTargets([])).toEqual([]);
  });
});

// WCAG 2.2 SC 2.5.8 Target Size (Minimum), exception "Inline": the target is in a sentence or its size is otherwise constrained by the line-height of non-target text.
describe('the target-size verdict, inline exception', () => {
  const facts = (over: Partial<InlineFacts> = {}): InlineFacts => ({ anchor: true, display: 'inline', sentence: true, drawsText: true, lineHeight: 18, ...over });
  const small = (desc: string, inline: InlineFacts, width = 90, height = 18) => ({ desc, receiver: desc, width, height, inline });
  it('exempts a small link that is inline, draws text and sits in a sentence', () => {
    expect(judgeTargets([small('a', facts())])).toEqual([]);
    expect(judgeTargets([small('a', facts({ lineHeight: INLINE_FLOOR }))])).toEqual([]);
  });
  it('does not exempt the same link when it is inline-block, naming why', () => {
    const out = judgeTargets([small('a', facts({ display: 'inline-block' }))]);
    expect(out).toHaveLength(1);
    expect(out[0]).toMatch(/90\.00 x 18\.00 CSS px, below 24 x 24: .*display is inline; this one is inline-block/);
  });
  it('does not exempt a link alone in its block, or in a list of links', () => {
    const out = judgeTargets([small('a', facts({ sentence: false }))]);
    expect(out[0]).toMatch(/exempt only inside a sentence; this one is alone in its block/);
    expect(judgeTargets([small('a', facts({ sentence: false })), small('a', facts({ sentence: false })), small('a', facts({ sentence: false }))])).toHaveLength(3);
  });
  it('does not exempt an icon-only link in a sentence', () => {
    expect(judgeTargets([small('a', facts({ drawsText: false }), 16, 16)])[0]).toMatch(/this one has no text/);
  });
  it('does not exempt a button in a sentence', () => {
    expect(judgeTargets([small('button[type=button]', facts({ anchor: false }))])[0]).toMatch(/only a link with an href is exempt/);
  });
  it('judges an exempt link on the floor: a collapsed line box fails', () => {
    const out = judgeTargets([small('a', facts({ lineHeight: 4 }), 90, 4)]);
    expect(out).toHaveLength(1);
    expect(out[0]).toMatch(/exempt from 24 x 24, but its line box is 4\.00 CSS px tall, below the 12 px floor/);
  });
  it('keeps judging a big link and a control that carries no facts (the plain rule)', () => {
    expect(judgeTargets([small('a', facts({ sentence: false }), 90, 32)])).toEqual([]);
    expect(judgeTargets([{ desc: 'button', receiver: 'button', width: 10, height: 10 }])[0]).toMatch(/10\.00 x 10\.00 CSS px, below 24 x 24$/);
  });
});

const held = (over: Partial<Held> = {}): Held => ({ child: 'svg', parent: 'span.icon', box: { left: 10, right: 34, top: 10, bottom: 34 }, within: { left: 10, right: 34, top: 10, bottom: 34 }, clipX: false, clipY: false, ...over });

describe('the containment verdict', () => {
  it('passes a box inside its holder, and one that is a pixel out (rounding)', () => {
    expect(judgeContainment([held(), held({ box: { left: 9.5, right: 34.5, top: 9.5, bottom: 34.5 } })])).toEqual([]);
  });
  it('refuses a box that leaves its holder on the block axis, naming both and the measured numbers', () => {
    const out = judgeContainment([held({ box: { left: 10, right: 34, top: 10, bottom: 160 } })]);
    expect(out).toHaveLength(1);
    expect(out[0]).toMatch(/svg lies outside span\.icon on the block axis: 10\.0\.\.160\.0 against 10\.0\.\.34\.0/);
  });
  it('refuses a box that leaves on the inline axis, on either side, and reports both axes when both are out', () => {
    expect(judgeContainment([held({ box: { left: 0, right: 34, top: 10, bottom: 34 } })]).join()).toMatch(/inline axis/);
    expect(judgeContainment([held({ box: { left: 10, right: 90, top: 10, bottom: 34 } })]).join()).toMatch(/inline axis/);
    expect(judgeContainment([held({ box: { left: 0, right: 90, top: 0, bottom: 90 } })])).toHaveLength(2);
  });
  it('does not judge an axis the holder clips, and still judges the other one', () => {
    const wide = { left: 10, right: 400, top: 10, bottom: 400 };
    expect(judgeContainment([held({ box: wide, clipX: true, clipY: true })])).toEqual([]);
    expect(judgeContainment([held({ box: wide, clipX: true })]).join()).toMatch(/block axis/);
    expect(judgeContainment([held({ box: wide, clipX: true })]).join()).not.toMatch(/inline axis/);
  });
});

const box = (left: number, right: number): Box => ({ left, right, top: 0, bottom: 24 });
const sw = (checked: boolean, track: Box, thumb: Box, input: Box, labelText: Box | null): Geometry => ({ kind: 'switch', checked, input, track, thumb, labelText });

describe('the direction verdict', () => {
  const ltr = sw(true, box(0, 48), box(26, 46), box(0, 48), box(56, 120));
  const rtl = sw(true, box(72, 120), box(74, 94), box(72, 120), box(0, 64));
  it('passes a switch that mirrors', () => {
    expect(judgeDirection(ltr, rtl)).toEqual([]);
  });
  it('refuses a thumb that does not move, a control off its track and a label on the wrong side', () => {
    expect(judgeDirection(ltr, { ...rtl, thumb: box(96, 116) }).join()).toMatch(/thumb/);
    expect(judgeDirection(ltr, { ...rtl, input: box(0, 48) }).join()).toMatch(/does not lie over its track/);
    expect(judgeDirection(ltr, { ...rtl, labelText: box(80, 140) }).join()).toMatch(/label text/);
  });
});

describe('the verdict of a known failure', () => {
  const BAD = /^this is the bad problem text$/;
  const entry = (over: Partial<KnownFailure> = {}): KnownFailure => ({ check: 'focus', component: 'A', row: 'x', reason: 'measured 2.1:1 where 3:1 is needed', match: [BAD], ...over });
  const list: KnownFailure[] = [entry()];
  const bad = 'this is the bad problem text';
  it('passes the problem an entry names, and returns the entry for the annotation', () => {
    expect(judge('focus', 'A', 'x', [bad], list)).toEqual([list[0]]);
  });
  it('fails a second, different problem in the same row, naming it, even though the row has an entry', () => {
    expect(() => judge('focus', 'A', 'x', [bad, 'a different one'], list)).toThrow(/focus A\/x[^]*a different one/);
    try {
      judge('focus', 'A', 'x', [bad, 'a different one'], list);
    } catch (e) {
      expect(String(e)).not.toMatch(/bad problem/);
    }
  });
  it('fails a row whose only problem is not the one the entry names', () => {
    expect(() => judge('focus', 'A', 'x', ['something else'], list)).toThrow(/something else/);
  });
  it('turns a fixed row, or one whose problem changed, into a stale entry', () => {
    expect(() => judge('focus', 'A', 'x', [], list)).toThrow(/stale known failure/);
  });
  it('judges staleness per pattern: a partial fix leaves a dead pattern that fails, naming it', () => {
    const one = /^the first problem of the row$/;
    const two = /^the second problem of the row$/;
    const e = [entry({ match: [one, two] })];
    expect(judge('focus', 'A', 'x', ['the first problem of the row', 'the second problem of the row'], e)).toHaveLength(1);
    expect(() => judge('focus', 'A', 'x', ['the first problem of the row'], e)).toThrow(/stale known failure[^]*second problem of the row/);
  });
  it('lets any pattern of any entry of the row excuse a problem', () => {
    const two = [entry({ match: [/^the first problem of the row$/] }), entry({ match: [/^the other problem of the row$/] })];
    expect(judge('focus', 'A', 'x', ['the first problem of the row', 'the other problem of the row'], two)).toHaveLength(2);
  });
  it('applies an entry only in the projects it names', () => {
    const narrow = [entry({ projects: ['narrow'] })];
    expect(judge('focus', 'A', 'x', [bad], narrow, 'narrow')).toHaveLength(1);
    expect(() => judge('focus', 'A', 'x', [bad], narrow, 'wide')).toThrow(/bad problem/);
    expect(judge('focus', 'A', 'x', [], narrow, 'wide')).toEqual([]);
  });
  it('fails an unlisted problem and passes an unlisted pass', () => {
    expect(() => judge('focus', 'A', 'y', [bad], list)).toThrow(/focus A\/y/);
    expect(judge('focus', 'A', 'y', [], list)).toEqual([]);
    expect(() => judge('rtl', 'A', 'x', [bad], list)).toThrow();
  });
  it('refuses a pattern with the g or y flag (its lastIndex would change the answer of a second test)', () => {
    expect(() => judge('focus', 'A', 'x', [bad], [entry({ match: [/^this is the bad problem text$/g] })])).toThrow(/g flag/);
    expect(() => judge('focus', 'A', 'x', [bad], [entry({ match: [/^this is the bad problem text$/y] })])).toThrow(/y flag/);
  });
  it.each([['/./', /./], ['/.*/', /.*/], ['/\\w+/', /\w+/], ['/^.*/', /^.*/], ['/^\\w+/', /^\w+/], ['an anchored but short pattern', /^bad one$/], ['a long but unanchored pattern', /this is the bad problem text/]])('refuses the broad pattern %s', (_n, rx) => {
    expect(patternFault(rx)).not.toBeNull();
    expect(() => judge('focus', 'A', 'x', [bad], [entry({ match: [rx] })])).toThrow(/pattern/);
  });
  it('accepts every pattern of the shipped list', () => {
    for (const k of KNOWN_FAILURES) for (const rx of k.match) expect(patternFault(rx), String(rx)).toBeNull();
  });
});

// The keyboard plan: a pure function over what the page reports about each control, in document order.
const ctl = (over: Partial<PlanControl> = {}): PlanControl => ({ radio: false, name: '', owner: null, checked: false, enabled: true, ...over });
const rad = (name: string, over: Partial<PlanControl> = {}): PlanControl => ctl({ radio: true, name, ...over });

describe('the focus plan (a radio group is one Tab stop)', () => {
  it('counts every enabled control once when there are no radios, and none that is disabled', () => {
    const stops = planStops([ctl(), ctl({ enabled: false }), ctl()]);
    expect(stops).toEqual([{ members: [0], walk: [] }, { members: [2], walk: [] }]);
  });
  it('makes one stop of one group of three, walked from the first when none is checked', () => {
    expect(planStops([rad('g'), rad('g'), rad('g')])).toEqual([{ members: [0, 1, 2], walk: [0, 1, 2] }]);
  });
  it('makes two stops of two groups', () => {
    expect(planStops([rad('a'), rad('a'), rad('b'), rad('b')])).toEqual([{ members: [0, 1], walk: [0, 1] }, { members: [2, 3], walk: [2, 3] }]);
  });
  it('leaves a disabled radio out of the group and of the walk', () => {
    expect(planStops([rad('g'), rad('g', { enabled: false }), rad('g')])).toEqual([{ members: [0, 2], walk: [0, 2] }]);
  });
  it('starts the walk at the checked radio (Tab lands there) and still visits every enabled radio once, wrapping round', () => {
    const stops = planStops([rad('g'), rad('g', { checked: true }), rad('g'), rad('g')]);
    expect(stops).toEqual([{ members: [0, 1, 2, 3], walk: [1, 2, 3, 0] }]);
    expect([...(stops[0]?.walk ?? [])].sort()).toEqual([0, 1, 2, 3]);
  });
  it('does not land on a disabled checked radio, and takes the first enabled one', () => {
    expect(planStops([rad('g', { checked: true, enabled: false }), rad('g'), rad('g')])).toEqual([{ members: [1, 2], walk: [1, 2] }]);
  });
  it('makes two groups of the same name in two different forms', () => {
    expect(planStops([rad('g', { owner: 0 }), rad('g', { owner: 0 }), rad('g', { owner: 1 }), rad('g', { owner: 1 })])).toEqual([{ members: [0, 1], walk: [0, 1] }, { members: [2, 3], walk: [2, 3] }]);
  });
  it('joins radios of the same name that have no form, and keeps one in a form apart', () => {
    expect(planStops([rad('g'), rad('g', { owner: 0 }), rad('g')]).map((s) => s.members)).toEqual([[0, 2], [1]]);
  });
  it('makes a radio with no name its own group, one stop each', () => {
    expect(planStops([rad(''), rad('')])).toEqual([{ members: [0], walk: [0] }, { members: [1], walk: [1] }]);
  });
  it('puts the stop of a group at the place of the radio Tab lands on, among the other controls', () => {
    const stops = planStops([rad('g'), ctl(), rad('g', { checked: true })]);
    expect(stops.map((s) => s.members)).toEqual([[1], [0, 2]]);
    expect(stops[1]?.walk).toEqual([2, 0]);
  });
});

// Forced colours: a text link is shaped by its underline.
describe('the forced-colours verdict for a text link', () => {
  const under = (over: Partial<{ line: string; clear: boolean; thickness: string }> = {}) => ({ line: 'underline', clear: false, thickness: '1px', ...over });
  const link = (over: Partial<Boundary> = {}): Boundary => ({ desc: 'a', boundary: null, ...over });
  it('accepts a visible underline, whatever else the line list holds, and the default thickness', () => {
    expect(underlineVisible(under())).toBe(true);
    expect(underlineVisible(under({ line: 'underline overline', thickness: 'auto' }))).toBe(true);
    expect(judgeBoundaries([link({ textLink: under() })])).toEqual([]);
  });
  it.each([
    ['no line', under({ line: 'none' })],
    ['an overline only', under({ line: 'overline' })],
    ['a transparent colour', under({ clear: true })],
    ['a zero thickness', under({ thickness: '0px' })],
  ])('refuses %s', (_why, u) => {
    expect(underlineVisible(u)).toBe(false);
    expect(judgeBoundaries([link({ textLink: u })]).join()).toMatch(/a: a text link needs a visible underline, or a border or outline, in forced-colours mode/);
  });
  it('accepts a border or outline with no underline', () => {
    expect(judgeBoundaries([link({ boundary: 'a: border 1px solid rgb(0, 0, 0)' })])).toEqual([]);
  });
  it('refuses a link with neither, and a control that is not a text link, with the old reason', () => {
    expect(judgeBoundaries([link({ textLink: under({ line: 'none' }) })])).toHaveLength(1);
    expect(judgeBoundaries([link()]).join()).toMatch(/the element that draws the control's shape has no visible non-transparent border or outline/);
  });
});
