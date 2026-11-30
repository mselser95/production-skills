// provenance: candidate (ttl 2027-03-01); no ratified clause behind it yet. The propagation rules are CSS Text Decoration Module Level 3, section 2.1 (line decoration), cited per case.
import { describe, expect, it } from 'vitest';
import { flowBreak, judgeBoundaries, underlineReach } from '../e2e/support/probes.ts';
import type { Boundary, FlowStep } from '../e2e/support/probes.ts';

const step = (over: Partial<FlowStep> = {}): FlowStep => ({ tag: 'span', display: 'inline', float: 'none', position: 'static', ...over });

describe('the flow walk: does a decoration on the anchor reach the text under it', () => {
  it('reaches a text the anchor holds itself, and one inside plain inline and block descendants', () => {
    expect(flowBreak([])).toBeNull();
    expect(flowBreak([step()])).toBeNull();
    expect(flowBreak([step({ tag: 'em' }), step({ display: 'block', tag: 'div' }), step({ display: 'flex' }), step({ display: 'contents' }), step({ position: 'relative' })])).toBeNull();
  });
  it.each([
    ['inline-block', 'an inline-block span'],
    ['inline-flex', 'an inline-flex span'],
    ['inline-grid', 'an inline-grid span'],
    ['inline-table', 'an inline-table span'],
  ])('does not reach into an atomic inline (%s)', (display, why) => {
    expect(flowBreak([step({ display })])).toBe(why);
  });
  it('does not reach a float or an absolutely or fixed positioned descendant (their display computes to block, so the display alone would miss them)', () => {
    expect(flowBreak([step({ display: 'block', float: 'left' })])).toBe('a floated span');
    expect(flowBreak([step({ display: 'block', position: 'absolute' })])).toBe('an absolutely positioned span');
    expect(flowBreak([step({ display: 'block', position: 'fixed' })])).toBe('an absolutely positioned span');
  });
  it('finds a break ABOVE the holder too (the holder is plain, an ancestor below the anchor is not)', () => {
    expect(flowBreak([step(), step({ display: 'inline-block', tag: 'b' })])).toBe('an inline-block b');
  });
});

describe('the underline reaches ALL the text a link draws, or the link is not marked', () => {
  const plain = { path: [step()] };
  const boxed = { path: [step({ display: 'inline-block' })] };
  it('is satisfied when every holder is in flow, or when no text is drawn', () => {
    expect(underlineReach([])).toBeNull();
    expect(underlineReach([plain, { path: [] }])).toBeNull();
  });
  it('names the broken holder; one broken holder among in-flow ones is enough (the conservative reading)', () => {
    expect(underlineReach([boxed])).toBe("the link's text is inside an inline-block span: an underline on the anchor does not reach it");
    expect(underlineReach([plain, boxed])).toMatch(/inside an inline-block span/);
  });
  const link = (over: Partial<Boundary> = {}): Boundary => ({ desc: 'a', boundary: null, textLink: { line: 'underline', clear: false, thickness: 'auto' }, ...over });
  it('fails the link in the verdict although the anchor computes a visible underline; a plain holder passes; a border passes first', () => {
    expect(judgeBoundaries([link({ holders: [boxed] })]).join()).toMatch(/a: the link's text is inside an inline-block span: an underline on the anchor does not reach it; the link has no border or outline either/);
    expect(judgeBoundaries([link({ holders: [plain] })])).toEqual([]);
    expect(judgeBoundaries([{ desc: 'a', boundary: 'a: border 1px solid rgb(0, 0, 0)', holders: [boxed] }])).toEqual([]);
  });
});
