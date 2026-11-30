// provenance: candidate (ttl 2027-03-01); no ratified clause behind it yet. The pin is a deliberate-edit guard, not a pinned measurement.
import { describe, expect, it } from 'vitest';
import { validateKnownFailures } from '../e2e/support/known-failures-check.ts';
import { KNOWN_FAILURES, KNOWN_FAILURES_PINNED } from '../e2e/support/known-failures.ts';
import type { KnownFailure } from '../e2e/support/known-failures.ts';

const kf = (over: Partial<KnownFailure> = {}): KnownFailure => ({ check: 'focus', component: 'A', row: 'x', reason: 'measured 2.1:1 where 3:1 is needed', match: [/^this is the problem text/], ...over });

describe('the known-failure list as a value', () => {
  it('has no finding when the list is as long as the pin says', () => {
    expect(validateKnownFailures([], 0)).toEqual([]);
    expect(validateKnownFailures([kf(), kf({ row: 'y' })], 2)).toEqual([]);
  });
  it('names both numbers when the list is longer than the pin', () => {
    expect(validateKnownFailures([kf()], 0)).toEqual(['the known-failure list has 1 entries and the pin says 0: growing the list is a deliberate edit of both']);
  });
  it('names both numbers when the list is shorter than the pin', () => {
    expect(validateKnownFailures([], 2)).toEqual(['the known-failure list has 0 entries and the pin says 2: growing the list is a deliberate edit of both']);
  });
  it('counts entries built by a helper call or a spread like any other', () => {
    const made = [kf(), kf({ row: 'y' })];
    expect(validateKnownFailures([...made], 0)[0]).toMatch(/has 2 entries and the pin says 0/);
    expect(validateKnownFailures(made.map((k) => kf({ row: k.row })), 1)[0]).toMatch(/has 2 entries and the pin says 1/);
  });
  it('refuses a pin that is not a non-negative integer', () => {
    expect(validateKnownFailures([], -1)[0]).toMatch(/not a non-negative integer/);
    expect(validateKnownFailures([], 0.5)[0]).toMatch(/not a non-negative integer/);
    expect(validateKnownFailures([], Number.NaN)[0]).toMatch(/not a non-negative integer/);
  });
  it('refuses an entry whose check is not one of the checks, whose reason is empty or whose patterns are missing or broad', () => {
    expect(validateKnownFailures([kf({ check: 'colour' as never })], 1).join()).toMatch(/entry 0: check "colour" is not one of focus, rtl/);
    expect(validateKnownFailures([kf({ reason: '  ' })], 1).join()).toMatch(/entry 0: reason is empty/);
    expect(validateKnownFailures([kf({ match: [] })], 1).join()).toMatch(/entry 0: match is not a non-empty array/);
    expect(validateKnownFailures([kf({ match: undefined as never })], 1).join()).toMatch(/entry 0: match is not a non-empty array/);
    expect(validateKnownFailures([kf({ match: ['^x' as never] })], 1).join()).toMatch(/not a RegExp/);
    expect(validateKnownFailures([kf({ match: [/.*/] })], 1).join()).toMatch(/entry 0: pattern .* not anchored/);
  });
  it('holds for the shipped list and its pin', () => {
    expect(validateKnownFailures(KNOWN_FAILURES, KNOWN_FAILURES_PINNED)).toEqual([]);
  });
});
