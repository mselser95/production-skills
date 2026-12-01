// provenance: candidate (ttl 2027-03-01); no ratified clause behind it yet. pinning: true for the numbers of today's tier (931 tests, 116 rows): they are the
// measured size of the tier at the time of writing, not a property of the design. The derivation itself (a limit that follows the size, a ceiling, an environment
// value that may only lower it) is what the cases below hold.
import { describe, expect, it } from 'vitest';
import { PROJECT_DEFS, SPEC_PROJECTS } from '../e2e/support/constants.ts';
import { BASE_MS, CEILING_MS, PER_TEST_MS, WORKERS, derive, fitsOneRun, largestSingleRunTests, limitFor, projectsFromArgv, testsFor } from '../e2e/support/time-limit.ts';

const names = PROJECT_DEFS.map((p) => p.name);

describe('the derived limit', () => {
  it('is the base alone for 0 tests', () => {
    expect(limitFor(0, undefined)).toEqual({ ms: BASE_MS, derivedMs: BASE_MS });
  });
  it('follows the size: base + tests x per-test budget / workers', () => {
    expect(limitFor(931, undefined).derivedMs).toBe(Math.ceil(BASE_MS + (931 * PER_TEST_MS) / WORKERS));
    expect(derive(932)).toBeGreaterThan(derive(931));
    expect(derive(2000) - derive(1000)).toBe((1000 * PER_TEST_MS) / WORKERS);
  });
  it("holds today's 931 tests (116 rows) in one run, under the ceiling", () => {
    expect(fitsOneRun(931)).toBe(true);
    expect(limitFor(931, undefined).ms).toBeLessThan(CEILING_MS);
  });
  it('trips at the first count past the ceiling and not before: the tier refuses to start and says it must be sharded', () => {
    const last = largestSingleRunTests();
    expect(last).toBeGreaterThan(931);
    expect(derive(last)).toBeLessThanOrEqual(CEILING_MS);
    expect(derive(last + 1)).toBeGreaterThan(CEILING_MS);
    expect(() => limitFor(last, undefined)).not.toThrow();
    expect(() => limitFor(last + 1, undefined)).toThrow(/outgrown one run.*Shard it: run one browser project at a time/s);
    expect(fitsOneRun(last + 1)).toBe(false);
  });
  it('refuses a count nobody computed', () => {
    for (const bad of [-1, 1.5, Number.NaN, Number.POSITIVE_INFINITY]) expect(() => limitFor(bad, undefined)).toThrow(/not a non-negative integer/);
  });
  it('lets the environment lower the limit, never raise it', () => {
    const d = derive(931);
    expect(limitFor(931, '60000').ms).toBe(60_000);
    expect(limitFor(931, String(d - 1)).ms).toBe(d - 1);
    expect(limitFor(931, String(d + 1)).ms).toBe(d);
    expect(limitFor(931, '99999999').ms).toBe(d);
  });
  it('ignores an environment value that is not a positive number', () => {
    const d = derive(931);
    for (const bad of ['', '  ', 'soon', 'NaN', 'Infinity', '-5', '0', '12abc']) expect(limitFor(931, bad).ms, JSON.stringify(bad)).toBe(d);
    expect(limitFor(931, undefined).ms).toBe(d);
  });
  it('keeps the environment from lifting the ceiling too: a refused size is refused whatever the environment says', () => {
    expect(() => limitFor(largestSingleRunTests() + 1, '1000')).toThrow(/outgrown one run/);
  });
});

describe('the number of tests of a selection', () => {
  const rows = 116;
  it("is 8 per row and 3 for the whole tier: today's 931", () => {
    expect(testsFor(rows, names, SPEC_PROJECTS)).toBe(931);
    expect(testsFor(0, names, SPEC_PROJECTS)).toBe(3);
  });
  it('is the sum of its projects, so the pieces of a sharded run add up to the tier', () => {
    const parts = names.map((n) => testsFor(rows, names, SPEC_PROJECTS, [n]));
    expect(parts).toEqual([4 * rows + 3, rows, rows, 2 * rows]);
    expect(parts.reduce((a, b) => a + b, 0)).toBe(testsFor(rows, names, SPEC_PROJECTS));
  });
  it('counts a spec that lists projects only in those, and every project when asked for none or for all', () => {
    // per project: rows 10 + focus 10 + media 11 + index 2 = 33, twice; the rtl spec (10) only in 'a'
    expect(testsFor(10, ['a', 'b'], { 'rtl.spec.ts': ['a'] })).toBe(2 * 33 + 10);
    expect(testsFor(rows, names, SPEC_PROJECTS, names)).toBe(931);
  });
  it('refuses an unknown project and a bad row count', () => {
    expect(() => testsFor(rows, names, SPEC_PROJECTS, ['narrow', 'huge'])).toThrow(/unknown project\(s\) "huge"/);
    expect(() => testsFor(-1, names, SPEC_PROJECTS)).toThrow(/row count/);
  });
});

describe('the projects a command line asks for', () => {
  it('reads --project=a, --project a b, -p a, and nothing from a line without one', () => {
    expect(projectsFromArgv(['--project=narrow'])).toEqual(['narrow']);
    expect(projectsFromArgv(['--project', 'narrow', 'wide', '--reporter=list'])).toEqual(['narrow', 'wide']);
    expect(projectsFromArgv(['-p', 'medium'])).toEqual(['medium']);
    expect(projectsFromArgv(['--list', 'e2e/rows.spec.ts'])).toEqual([]);
  });
});
