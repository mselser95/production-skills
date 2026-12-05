// provenance: candidate (ttl 2027-03-01); no ratified clause behind it yet. pinning: true for the numbers of today's tier (940 tests, 116 rows): they are the
// measured size of the tier at the time of writing, not a property of the design. The derivation itself (a limit that follows the size, a ceiling, an environment
// value that may only lower it) is what the cases below hold.
import { readdirSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { PROJECT_DEFS, SPEC_PROJECTS, SPEC_TABLE, SPEC_TABLE_JSON, parseSpecTable } from '../e2e/support/constants.ts';
import { BASE_MS, BOOLEAN_OPTIONS, CEILING_MS, OPTIONAL_VALUE_OPTIONS, SHORT_TO_LONG, VALUE_OPTIONS, VARIADIC_OPTIONS, scanArgv, PER_TEST_MS, WORKERS, derive, fitsOneRun, largestSingleRunTests, limitFor, planFor, projectMatcher, projectsFromArgv, pwdebugOn, selectionFromArgv, testsFor } from '../e2e/support/time-limit.ts';

const names = PROJECT_DEFS.map((p) => p.name);

describe('the derived limit', () => {
  it('is the base alone for 0 tests', () => {
    expect(limitFor(0, undefined)).toEqual({ ms: BASE_MS, derivedMs: BASE_MS });
  });
  it('follows the size: base + tests x per-test budget / workers', () => {
    expect(limitFor(940, undefined).derivedMs).toBe(Math.ceil(BASE_MS + (940 * PER_TEST_MS) / WORKERS));
    expect(derive(941)).toBeGreaterThan(derive(940));
    expect(derive(2000) - derive(1000)).toBe((1000 * PER_TEST_MS) / WORKERS);
  });
  it("holds today's 940 tests (116 rows) in one run, under the ceiling", () => {
    expect(fitsOneRun(940)).toBe(true);
    expect(limitFor(940, undefined).ms).toBeLessThan(CEILING_MS);
  });
  it('trips at the first count past the ceiling and not before: the tier refuses to start and says it must be sharded', () => {
    const last = largestSingleRunTests();
    expect(last).toBeGreaterThan(940);
    expect(derive(last)).toBeLessThanOrEqual(CEILING_MS);
    expect(derive(last + 1)).toBeGreaterThan(CEILING_MS);
    expect(() => limitFor(last, undefined)).not.toThrow();
    expect(() => limitFor(last + 1, undefined)).toThrow(/outgrown one run.*Shard it: run one browser project at a time/s);
    // the refusal says HOW: the suite's local way, the runner's per-project way, and that the monorepo's CI must run the tier per project
    expect(() => limitFor(last + 1, undefined)).toThrow(/GALLERY_TIER_SHARDED=1.*playwright test --project=<name>.*the monorepo's CI must run this tier per project/s);
    expect(fitsOneRun(last + 1)).toBe(false);
  });
  it('refuses a count nobody computed', () => {
    for (const bad of [-1, 1.5, Number.NaN, Number.POSITIVE_INFINITY]) expect(() => limitFor(bad, undefined)).toThrow(/not a non-negative integer/);
  });
  it('lets the environment lower the limit, never raise it', () => {
    const d = derive(940);
    expect(limitFor(940, '60000').ms).toBe(60_000);
    expect(limitFor(940, String(d - 1)).ms).toBe(d - 1);
    expect(limitFor(940, String(d + 1)).ms).toBe(d);
    expect(limitFor(940, '99999999').ms).toBe(d);
  });
  it('ignores an environment value that is not a positive number', () => {
    const d = derive(940);
    for (const bad of ['', '  ', 'soon', 'NaN', 'Infinity', '-5', '0', '12abc']) expect(limitFor(940, bad).ms, JSON.stringify(bad)).toBe(d);
    expect(limitFor(940, undefined).ms).toBe(d);
  });
  it('keeps the environment from lifting the ceiling too: a refused size is refused whatever the environment says', () => {
    expect(() => limitFor(largestSingleRunTests() + 1, '1000')).toThrow(/outgrown one run/);
  });
});

describe('the number of tests of a selection', () => {
  const rows = 116;
  it("is 8 per row and 12 for the whole tier: today's 940", () => {
    expect(testsFor(rows, names, SPEC_PROJECTS)).toBe(940);
    expect(testsFor(0, names, SPEC_PROJECTS)).toBe(12);
  });
  it('is the sum of its projects, so the pieces of a sharded run add up to the tier', () => {
    const parts = names.map((n) => testsFor(rows, names, SPEC_PROJECTS, [n]));
    expect(parts).toEqual([4 * rows + 12, rows, rows, 2 * rows]);
    expect(parts.reduce((a, b) => a + b, 0)).toBe(testsFor(rows, names, SPEC_PROJECTS));
  });
  it('counts a spec that lists projects only in those, and every project when asked for none or for all', () => {
    // per project: rows 10 + focus 10 + media 11 + index 2 + docs 9 = 42, twice; the rtl spec (10) only in 'a'
    expect(testsFor(10, ['a', 'b'], { 'rtl.spec.ts': ['a'] })).toBe(2 * 42 + 10);
    expect(testsFor(rows, names, SPEC_PROJECTS, names)).toBe(940);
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
    expect(projectsFromArgv(['-p', 'medium'])).toEqual([]); // the runner has no -p
    expect(projectsFromArgv(['--list', 'e2e/rows.spec.ts'])).toEqual([]);
  });
});

describe('the one table of the specs', () => {
  const dir = fileURLToPath(new URL('../e2e/', import.meta.url));
  it('has a key for every spec file of e2e/ and no other: a spec added or removed without the table is red', () => {
    expect(Object.keys(SPEC_TABLE).sort()).toEqual(readdirSync(dir).filter((f) => f.endsWith('.spec.ts')).sort());
  });
  it('is the one source of the config\'s per-project ignore list: SPEC_PROJECTS is derived from it', () => {
    expect(SPEC_PROJECTS).toEqual({ 'focus.spec.ts': ['narrow', 'narrow-dark'], 'rtl.spec.ts': ['narrow'], 'media.spec.ts': ['narrow'], 'index.spec.ts': ['narrow'], 'docs.spec.ts': ['narrow'] });
    expect(parseSpecTable(SPEC_TABLE_JSON, names)).toEqual(SPEC_TABLE);
  });
  it('refuses a table that is not strictly shaped', () => {
    const one = (row: string): string => `{ "a.spec.ts": ${row} }`;
    expect(() => parseSpecTable(one('{ "projects": "all", "perRow": [], "fixed": [], "extra": 1 }'), names)).toThrow(/exactly projects, perRow and fixed/);
    expect(() => parseSpecTable(one('{ "projects": ["ghost"], "perRow": [], "fixed": [] }'), names)).toThrow(/unknown one \(ghost\)/);
    expect(() => parseSpecTable(one('{ "projects": "all", "perRow": [""], "fixed": [] }'), names)).toThrow(/non-empty strings/);
    expect(() => parseSpecTable('{ "a.ts": {} }', names)).toThrow(/not a spec file name/);
  });
});

describe('the projects a command line selects (the runner matches case-insensitively, with `*`)', () => {
  it('matches the way the runner does', () => {
    expect(projectMatcher('Narrow').test('narrow')).toBe(true);
    expect(projectMatcher('narrow*').test('narrow-dark')).toBe(true);
    expect(projectMatcher('narrow').test('narrow-dark')).toBe(false);
    expect(projectMatcher('*').test('wide')).toBe(true);
    expect(projectMatcher('n.rrow').test('narrow')).toBe(false);
  });
  it('resolves a selection, or says it could not', () => {
    expect(selectionFromArgv(['--project=Narrow'], names)).toMatchObject({ selected: ['narrow'], resolved: true });
    expect(selectionFromArgv(['--project=narrow*'], names)).toMatchObject({ selected: ['narrow', 'narrow-dark'], resolved: true });
    expect(selectionFromArgv(['--project', 'wide', 'MEDIUM'], names)).toMatchObject({ selected: ['medium', 'wide'] });
    // the runner has no `-p` (it answers "unknown option '-p'" and runs nothing): the resolver does not read it, and a line it does not understand never sizes a SMALLER run than the whole tier
    expect(selectionFromArgv(['--project=wide', '-p', 'narrow'], names)).toMatchObject({ selected: ['wide'] });
    expect(selectionFromArgv(['-p', 'narrow'], names)).toMatchObject({ selected: [], resolved: true });
    expect(selectionFromArgv(['--project=ghost'], names)).toMatchObject({ selected: [], resolved: false });
    expect(selectionFromArgv(['--project=wide', '--project=ghost'], names)).toMatchObject({ selected: [], resolved: false });
    expect(selectionFromArgv(['--list'], names)).toMatchObject({ selected: [], resolved: true, workers: WORKERS, repeat: 1, interactive: false });
  });
  it('reads workers, repeat-each and the interactive options', () => {
    expect(selectionFromArgv(['--workers=1'], names).workers).toBe(1);
    expect(selectionFromArgv(['-j', '1'], names).workers).toBe(1);
    expect(selectionFromArgv(['--workers=8'], names).workers).toBe(WORKERS);
    expect(selectionFromArgv(['--workers', '1'], names).workers).toBe(1);
    expect(selectionFromArgv(['-j1'], names).workers).toBe(1);
    expect(selectionFromArgv(['-xj1'], names).workers).toBe(1);
    expect(selectionFromArgv(['-j8'], names).workers).toBe(WORKERS);
    expect(selectionFromArgv(['-j', '2'], names).workers).toBe(WORKERS);
    expect(selectionFromArgv(['--workers=3', '--workers=1'], names).workers).toBe(1); // the last one wins, as in the runner
    expect(selectionFromArgv(['--', '-j1'], names).workers).toBe(WORKERS);
    for (const a of [['--workers=50%'], ['--workers', '50%'], ['-j50%'], ['-j', '50%'], ['--workers=0'], ['--workers=x'], ['--workers'], ['-j'], ['--workers', '--list']]) {
      expect(selectionFromArgv(a, names).unmodelled, a.join(' ')).toMatch(/--workers/);
    }
    expect(selectionFromArgv(['-j1', '--workers=2'], names).unmodelled).toBeUndefined();
    for (const a of [['--trace=on'], ['--trace', 'on'], ['--trace=retain-on-failure'], ['--trace']]) expect(selectionFromArgv(a, names).unmodelled, a.join(' ')).toMatch(/--trace/);
    for (const a of [['--trace=off'], ['--trace', 'off'], ['--list']]) expect(selectionFromArgv(a, names).unmodelled, a.join(' ')).toBeUndefined();
    expect(selectionFromArgv(['--repeat-each=3'], names).repeat).toBe(3);
    expect(selectionFromArgv(['--repeat-each', '3'], names).repeat).toBe(3);
    for (const a of ['--debug', '--debug=cli', '--ui', '--headed', '--ui-port=1234']) expect(selectionFromArgv([a], names).interactive, a).toBe(true);
    expect(selectionFromArgv(['--', '--debug'], names).interactive).toBe(false);
  });
});

describe('the limit the config applies, per command line (116 rows: 940 tests)', () => {
  const rows = 116;
  const plan = (...argv: string[]) => planFor(rows, names, SPEC_PROJECTS, argv, undefined);
  const whole = derive(940);
  it('is the size\'s own limit for the whole tier and for a piece, however the project is written', () => {
    expect(plan()).toMatchObject({ tests: 940, ms: whole, mode: 'derived' });
    expect(plan('--project=narrow')).toMatchObject({ tests: 476, ms: derive(476), mode: 'derived' });
    expect(plan('--project', 'narrow')).toMatchObject({ tests: 476, ms: derive(476) });
    expect(plan('--project=Narrow')).toMatchObject({ tests: 476, ms: derive(476) });
    expect(plan('--project=narrow*')).toMatchObject({ tests: 708, ms: derive(708) });
    expect(plan('--project=wide', '--project=medium')).toMatchObject({ tests: 232, ms: derive(232) });
    expect(plan('--project', 'wide', 'medium')).toMatchObject({ tests: 232 });
    expect(plan('-p', 'NARROW-DARK')).toMatchObject({ tests: 940, ms: whole }); // no `-p` in the runner: never a smaller count than what would run
    expect(plan('--project=*')).toMatchObject({ tests: 940, ms: whole });
  });
  it('falls back to the whole tier\'s limit for a selection it cannot resolve, never refuses it', () => {
    expect(plan('--project=ghost')).toMatchObject({ tests: 940, ms: whole, mode: 'derived' });
    expect(plan('--project=wide', '--project=ghost')).toMatchObject({ tests: 940, ms: whole });
  });
  it('counts fewer workers and repeats; held to the ceiling, not refused (a person\'s run is not the CI tier)', () => {
    expect(plan('--workers=1', '--project=wide')).toMatchObject({ tests: 116, ms: derive(116, 1), mode: 'scaled' });
    expect(plan('--repeat-each=3', '--project=wide')).toMatchObject({ tests: 348, ms: derive(348), mode: 'scaled' });
    expect(plan('--workers=1')).toMatchObject({ tests: 940, derivedMs: derive(940, 1), ms: CEILING_MS, mode: 'scaled' });
    expect(plan('--workers=4')).toMatchObject({ ms: whole, mode: 'derived' });
    for (const a of [['-j1'], ['-j', '1'], ['--workers', '1']]) expect(plan(...a), a.join(' ')).toMatchObject({ tests: 940, ms: CEILING_MS, derivedMs: derive(940, 1), mode: 'scaled' });
    expect(plan('-j1', '--project=wide')).toMatchObject({ tests: 116, ms: derive(116, 1), mode: 'scaled' });
  });
  it('gives an interactive run the ceiling: the derived limit is disabled', () => {
    for (const a of ['--debug', '--ui', '--headed']) expect(plan(a, '--project=wide'), a).toMatchObject({ ms: CEILING_MS, mode: 'ceiling' });
  });
  it('fails safe to the ceiling for what slows tests and is not modelled: a percentage of workers, tracing, PWDEBUG', () => {
    for (const a of [['--workers=50%'], ['-j50%'], ['--workers', '50%'], ['-j', '50%'], ['--trace=on'], ['--trace', 'retain-on-failure']]) {
      expect(plan(...a, '--project=wide'), a.join(' ')).toMatchObject({ ms: CEILING_MS, mode: 'ceiling', tests: 116 });
    }
    expect(plan('--trace=off', '--project=wide')).toMatchObject({ ms: derive(116), mode: 'derived' });
    expect(planFor(rows, names, SPEC_PROJECTS, ['--project=wide'], undefined, '1')).toMatchObject({ ms: CEILING_MS, mode: 'ceiling' });
    expect(planFor(rows, names, SPEC_PROJECTS, ['--project=wide'], undefined, '')).toMatchObject({ ms: derive(116), mode: 'derived' });
    expect(planFor(rows, names, SPEC_PROJECTS, ['--project=wide'], undefined, undefined)).toMatchObject({ ms: derive(116), mode: 'derived' });
    expect(planFor(rows, names, SPEC_PROJECTS, ['--workers=50%', '--project=wide'], '1000').ms).toBe(1000);
  });
  it('lets the environment lower any of them, never raise', () => {
    expect(planFor(rows, names, SPEC_PROJECTS, ['--project=wide'], '1000').ms).toBe(1000);
    expect(planFor(rows, names, SPEC_PROJECTS, ['--debug'], '1000').ms).toBe(1000);
    expect(planFor(rows, names, SPEC_PROJECTS, ['--project=wide'], '99999999').ms).toBe(derive(116));
  });
  it('still refuses the default shape of a tier that has outgrown one run', () => {
    expect(() => planFor(200, names, SPEC_PROJECTS, [], undefined)).toThrow(/outgrown one run/);
    expect(() => planFor(200, names, SPEC_PROJECTS, ['--project=narrow'], undefined)).not.toThrow();
  });
  describe('a listing (--list) runs no test and is never refused', () => {
    const big = 200; // rows: the whole tier derives a limit past the ceiling
    const bigPlan = (...argv: string[]) => planFor(big, names, SPEC_PROJECTS, argv, undefined);
    it('reads --list as a listing-only line, and only before a bare `--`', () => {
      expect(selectionFromArgv(['--list'], names).listOnly).toBe(true);
      expect(selectionFromArgv(['--project=wide', '--list'], names).listOnly).toBe(true);
      expect(selectionFromArgv(['--project=wide'], names).listOnly).toBe(false);
      expect(selectionFromArgv(['--', '--list'], names).listOnly).toBe(false);
    });
    it('is not refused past the ceiling, gets the listing mode and the ceiling, and still reports the size of the whole tier', () => {
      expect(derive(testsFor(big, names, SPEC_PROJECTS))).toBeGreaterThan(CEILING_MS);
      expect(() => bigPlan()).toThrow(/outgrown one run/); // the same tier, as a run, is refused
      expect(bigPlan('--list')).toMatchObject({ mode: 'listing', ms: CEILING_MS, tests: testsFor(big, names, SPEC_PROJECTS), selected: [] });
    });
    it('keeps the size of the selection: --list --project=wide lists, and reports, only that project', () => {
      expect(plan('--list', '--project=wide')).toMatchObject({ mode: 'listing', ms: CEILING_MS, tests: 116, selected: ['wide'], derivedMs: derive(116) });
      expect(plan('--list', '--project=wide')).toMatchObject({ tests: plan('--project=wide').tests });
    });
    it('takes the listing mode with fewer workers (not scaled, no warning) and with an interactive option (not ceiling)', () => {
      const lines: string[] = [];
      expect(planFor(big, names, SPEC_PROJECTS, ['--list', '--workers=1'], undefined, undefined, (l) => lines.push(l))).toMatchObject({ mode: 'listing', ms: CEILING_MS });
      expect(plan('--list', '--workers=1', '--project=wide')).toMatchObject({ mode: 'listing', tests: 116, derivedMs: derive(116, 1) });
      expect(plan('--list', '--headed')).toMatchObject({ mode: 'listing', ms: CEILING_MS, tests: 940 });
      expect(lines).toEqual([]);
    });
    it('does NOT list when a UI option pre-empts it (the runner enters UI mode before it reads --list): the line is the interactive run it is, never refused', () => {
      // runner 1.65.1, testActions.js runTests: `if (opts.ui || opts.uiHost || opts.uiPort)` runs UI mode BEFORE `listMode` is read; --headed, --debug and --last-failed do not pre-empt it.
      for (const a of [['--ui', '--list'], ['--list', '--ui'], ['--ui-port', '0', '--list'], ['--ui-port=0', '--list'], ['--ui-host', 'h', '--list'], ['--list', '--ui-host=h']]) {
        expect(selectionFromArgv(a, names), a.join(' ')).toMatchObject({ listOnly: false, interactive: true });
        expect(bigPlan(...a), a.join(' ')).toMatchObject({ mode: 'ceiling', ms: CEILING_MS }); // past the ceiling: no refusal, the interactive mode's own ceiling
        expect(plan(...a, '--project=wide'), a.join(' ')).toMatchObject({ mode: 'ceiling', ms: CEILING_MS, tests: 116 });
      }
      expect(() => bigPlan('--ui', '--list')).not.toThrow();
    });
    it('does NOT pre-empt the listing with an EMPTY --ui-port/--ui-host value: the runner does not enter UI mode then, the line lists', () => {
      // probed on runner 1.65.1 with a trivial config: `--ui-port= --list`, `--ui-port '' --list`, `--ui-host '' --list` and `--ui-host= --list` each print the listing (rc 0): an empty value is falsy in `opts.uiHost || opts.uiPort`.
      for (const a of [['--ui-port=', '--list'], ['--ui-port', '', '--list'], ['--ui-host', '', '--list'], ['--ui-host=', '--list'], ['--list', '--ui-port=']]) {
        expect(selectionFromArgv(a, names), JSON.stringify(a)).toMatchObject({ listOnly: true });
        expect(bigPlan(...a), JSON.stringify(a)).toMatchObject({ mode: 'listing', ms: CEILING_MS });
      }
      // `interactive` follows the option's presence; the listing wins in the plan
      expect(selectionFromArgv(['--ui-port=', '--list'], names)).toMatchObject({ listOnly: true, interactive: true });
      expect(plan('--ui-host', '', '--list', '--project=wide')).toMatchObject({ mode: 'listing', ms: CEILING_MS, tests: 116 });
      // the control: the same option with a value DOES pre-empt
      expect(selectionFromArgv(['--ui-port=0', '--list'], names)).toMatchObject({ listOnly: false, interactive: true });
      expect(bigPlan('--ui-port=0', '--list')).toMatchObject({ mode: 'ceiling' });
    });
    it('stops a variadic --project at a UI option and a bare `--`: `--project a --ui --list` is not a listing, `--list -- --ui` is', () => {
      expect(selectionFromArgv(['--project', 'wide', '--ui', '--list'], names)).toMatchObject({ listOnly: false, interactive: true });
      expect(bigPlan('--project', 'wide', '--ui', '--list')).toMatchObject({ mode: 'ceiling', ms: CEILING_MS });
      // after a bare `--` the word is a positional (a test file filter), not an option
      expect(selectionFromArgv(['--list', '--', '--ui'], names)).toMatchObject({ listOnly: true, interactive: false });
      expect(bigPlan('--list', '--', '--ui')).toMatchObject({ mode: 'listing', ms: CEILING_MS });
    });
    it('plans a listing for `--list --ui-host` (value missing): safe, the runner refuses that line with a usage error (rc 1) before it lists or runs anything', () => {
      // probed on runner 1.65.1: `--list --ui-host` -> "error: option '--ui-host <host>' argument missing", rc 1. The module's plan is moot: no test starts.
      expect(selectionFromArgv(['--list', '--ui-host'], names)).toMatchObject({ listOnly: true, interactive: true });
      expect(bigPlan('--list', '--ui-host')).toMatchObject({ mode: 'listing', ms: CEILING_MS });
    });
    it('still lists with --headed, --debug and --last-failed (they do not pre-empt --list), in either order', () => {
      for (const a of [['--headed', '--list'], ['--list', '--headed'], ['--debug', '--list'], ['--debug=cli', '--list'], ['--last-failed', '--list']]) {
        expect(bigPlan(...a), a.join(' ')).toMatchObject({ mode: 'listing', ms: CEILING_MS });
      }
    });
    it('reads --ui as a VALUE, not an option, where another option takes it: `--output --ui --list` lists', () => {
      expect(selectionFromArgv(['--output', '--ui', '--list'], names)).toMatchObject({ listOnly: true, interactive: false });
      expect(bigPlan('--output', '--ui', '--list')).toMatchObject({ mode: 'listing' });
    });
    it('does not turn a run into a listing: without --list the whole tier past the ceiling is refused with the sharding message', () => {
      expect(() => bigPlan('--headed')).not.toThrow(); // interactive: the ceiling, as before
      expect(() => bigPlan('--project=narrow', '--workers=2')).not.toThrow();
      expect(() => bigPlan()).toThrow(/Shard it: run one browser project at a time/);
      expect(() => bigPlan('--grep=nothing')).toThrow(/outgrown one run/);
    });
  });
});

describe('the leftovers of the review: odd command lines, PWDEBUG as the runner reads it, and an honest limit past the ceiling', () => {
  const rows = 116;
  const plan = (...argv: string[]) => planFor(rows, names, SPEC_PROJECTS, argv, undefined, undefined, () => undefined);
  it('takes a spec path after --project for a project name it cannot resolve: the whole tier, never a smaller run', () => {
    expect(selectionFromArgv(['--project', 'narrow', 'wide', 'rows.spec.ts'], names)).toMatchObject({ selected: [], resolved: false });
    expect(plan('--project', 'narrow', 'wide', 'rows.spec.ts')).toMatchObject({ tests: 940, ms: derive(940), mode: 'derived' });
  });
  it('gives zero workers the ceiling (not a count of workers)', () => {
    expect(selectionFromArgv(['-j0'], names).unmodelled).toMatch(/--workers/);
    expect(plan('-j0', '--project=wide')).toMatchObject({ tests: 116, ms: CEILING_MS, mode: 'ceiling' });
  });
  it('counts a repeat-each of zero as 1 (nothing to multiply by)', () => {
    expect(selectionFromArgv(['--repeat-each=0'], names).repeat).toBe(1);
    expect(plan('--repeat-each=0', '--project=wide')).toMatchObject({ tests: 116, ms: derive(116), mode: 'derived' });
  });
  it('gives --trace followed by a positional word the ceiling (the word is taken as its value)', () => {
    expect(selectionFromArgv(['--trace', 'rows.spec.ts'], names).unmodelled).toMatch(/--trace/);
    expect(plan('--trace', 'rows.spec.ts', '--project=wide')).toMatchObject({ tests: 116, ms: CEILING_MS, mode: 'ceiling' });
  });
  it('reads PWDEBUG the way the installed runner does: unset, empty, 0 and false are off; anything else is on', () => {
    for (const off of [undefined, '', '0', 'false']) expect(pwdebugOn(off), String(off)).toBe(false);
    for (const on of ['1', 'console', 'inspector', 'true', 'False', ' 0', 'yes']) expect(pwdebugOn(on), on).toBe(true);
    for (const off of ['0', 'false']) expect(planFor(rows, names, SPEC_PROJECTS, ['--project=wide'], undefined, off)).toMatchObject({ ms: derive(116), mode: 'derived' });
    expect(planFor(rows, names, SPEC_PROJECTS, ['--project=wide'], undefined, 'console')).toMatchObject({ ms: CEILING_MS, mode: 'ceiling' });
  });
  it('warns once, in plain words, when a scaled run derives more than the ceiling it gets: not refused, the ceiling not raised', () => {
    const lines: string[] = [];
    const p = planFor(rows, names, SPEC_PROJECTS, ['-j1'], undefined, undefined, (l) => lines.push(l));
    expect(p).toMatchObject({ mode: 'scaled', ms: CEILING_MS, derivedMs: derive(940, 1) });
    expect(lines).toHaveLength(1);
    expect(lines[0]).toContain(`${Math.round(derive(940, 1) / 1000)} s`);
    expect(lines[0]).toContain(`${CEILING_MS / 1000} s`);
    expect(lines[0]).toMatch(/likely to time out/);
    expect(lines[0]).toMatch(/--project=<name>/);
  });
  it('says nothing when the scaled limit fits the ceiling, or in any other mode', () => {
    const lines: string[] = [];
    const w = (l: string) => lines.push(l);
    planFor(rows, names, SPEC_PROJECTS, ['-j1', '--project=wide'], undefined, undefined, w);
    planFor(rows, names, SPEC_PROJECTS, [], undefined, undefined, w);
    planFor(rows, names, SPEC_PROJECTS, ['--debug', '-j1'], undefined, undefined, w);
    expect(lines).toEqual([]);
  });
});

// The Options block of the help of the runner's test command, copied from the real output of the pinned runner, version 1.65.1 (the suite's live part compares the real one on every run).
const RUNNER_HELP_OPTIONS = `
  --add-reporter <reporter>        Reporter to add on top of the configured
  --browser <browser>              Browser to use for tests, one of "all",
  -c, --config <file>              Configuration file, or a test directory with
  --debug [mode]                   Run tests with Playwright Inspector. Shortcut
  --fail-on-flaky-tests            Fail if any test is flagged as flaky
  --forbid-only                    Fail if test.only is called (default: false)
  --fully-parallel                 Run all tests in parallel (default: false)
  -g, --grep <grep>                Only run tests matching this regular
  -G, --grep-invert <grep>         Only run tests that do not match this regular
  --global-timeout <timeout>       Maximum time this test suite can run in
  --headed                         Run tests in headed browsers (default:
  --ignore-snapshots               Ignore screenshot and snapshot expectations
  -j, --workers <workers>          Number of concurrent workers or percentage of
  --last-failed                    Only re-run the failures
  --last-failed-file <file>        Override the default path for the last-run
  --list                           Collect all the tests and report them, but do
  --max-failures <N>               Stop after the first N failures
  --no-deps                        Do not run project dependencies
  --only-changed [ref]             Only run test files that have been changed
  --output <dir>                   Folder for output artifacts (default:
  --pass-with-no-tests             Makes test run succeed even if no tests were
  --project <project-name...>      Only run tests from the specified list of
  --quiet                          Suppress stdio
  --repeat-each <N>                Run each test N times (default: 1)
  --reporter <reporter>            Reporter to use, comma-separated, can be
  --retries <retries>              Maximum retry count for flaky tests, zero for
  --run-agents <mode>              Run agents to generate the code for
  --shard <shard>                  Shard tests and execute only the selected
  --shuffle [seed]                 Schedule test files, and tests in parallel
  --test-list <file>               Path to a file containing a list of tests to
  --test-list-invert <file>        Path to a file containing a list of tests to
  --timeout <timeout>              Specify test timeout threshold in
  --trace <mode>                   Force tracing mode (choices: "on", "off",
  --tsconfig <path>                Path to a single tsconfig applicable to all
  -u, --update-snapshots [mode]    Update snapshots with actual results. Running
  --ui                             Run tests in interactive UI mode
  --ui-host <host>                 Host to serve UI on; specifying this option
  --ui-port <port>                 Port to serve UI on, 0 for any free port;
  --update-source-method <method>  Chooses the way source is updated (default:
  -x                               Stop after the first failure
  -h, --help                       display help for command
`;

/** The options of a help text: one entry per option line (a line indented by two spaces and starting with a dash), with the flags it lists and the shape of its value. */
function parseHelpOptions(help: string): { flags: string[]; kind: 'required' | 'optional' | 'boolean'; variadic: boolean }[] {
  const out: { flags: string[]; kind: 'required' | 'optional' | 'boolean'; variadic: boolean }[] = [];
  for (const line of help.split('\n')) {
    const m = /^ {2}(-[^ ,]+(?:, -[^ ,]+)?)(?: ([<[])(\S*))?(?: {2,}|$)/.exec(line);
    if (m === null) continue;
    out.push({ flags: (m[1] ?? '').split(', '), kind: m[2] === '<' ? 'required' : m[2] === '[' ? 'optional' : 'boolean', variadic: (m[3] ?? '').includes('...') });
  }
  return out;
}

describe("the runner's option table (the scanner's two sets) against the help of the pinned runner", () => {
  const opts = parseHelpOptions(RUNNER_HELP_OPTIONS);
  it('reads the fixture as the whole option list (a parser that finds nothing would pass every check below)', () => {
    expect(opts.length).toBe(41);
    expect(opts.flatMap((o) => o.flags)).toContain('--project');
  });
  it('has every option of the help in exactly the set that matches its shape, and no option the help lacks', () => {
    for (const o of opts) {
      for (const f of o.flags) {
        if (o.kind === 'boolean') {
          expect(BOOLEAN_OPTIONS.has(f), `${f} (takes no value) is in BOOLEAN_OPTIONS`).toBe(true);
          expect(VALUE_OPTIONS.has(f), `${f} is not in VALUE_OPTIONS`).toBe(false);
        } else {
          expect(VALUE_OPTIONS.has(f), `${f} (takes a value) is in VALUE_OPTIONS`).toBe(true);
          expect(BOOLEAN_OPTIONS.has(f), `${f} is not in BOOLEAN_OPTIONS`).toBe(false);
          expect(OPTIONAL_VALUE_OPTIONS.has(f), `${f} optional-ness`).toBe(o.kind === 'optional');
        }
      }
    }
    const listed = new Set(opts.flatMap((o) => o.flags));
    for (const f of [...VALUE_OPTIONS, ...BOOLEAN_OPTIONS]) expect(listed.has(f), `${f} is in the help`).toBe(true);
    for (const f of OPTIONAL_VALUE_OPTIONS) expect(VALUE_OPTIONS.has(f), `${f} optional but not a value option`).toBe(true);
  });
  it('has the short->long alias map of the help (every `-x, --long` pair, and no other)', () => {
    const pairs = opts.filter((o) => o.flags.length === 2).map((o) => `${o.flags[0] ?? ''}=${o.flags[1] ?? ''}`).sort();
    expect(pairs.length).toBeGreaterThan(0);
    expect(Object.entries(SHORT_TO_LONG).map(([s, l]) => `${s}=${l}`).sort()).toEqual(pairs);
  });
  it('has the variadic options of the help (`<name...>`), and no other', () => {
    const variadic = opts.filter((o) => o.variadic).map((o) => o.flags[o.flags.length - 1] ?? '').sort();
    expect(variadic).toEqual(['--project']);
    expect([...VARIADIC_OPTIONS].sort()).toEqual(variadic);
  });
  it('sees a variadic-ness or an alias that changed in a help text (the parser reads them, so the checks above can go red)', () => {
    const grepVariadic = parseHelpOptions(RUNNER_HELP_OPTIONS.replace('-g, --grep <grep>', '-g, --grep <grep...>'));
    expect(grepVariadic.filter((o) => o.variadic).map((o) => o.flags.join(','))).toEqual(['-g,--grep', '--project']);
    const renamed = parseHelpOptions(RUNNER_HELP_OPTIONS.replace('-j, --workers', '-k, --workers'));
    expect(renamed.find((o) => o.flags.includes('--workers'))?.flags).toEqual(['-k', '--workers']);
  });
});

describe('an option value or an unknown option is never read as --list or an interactive flag (when unsure, it is a RUN)', () => {
  const big = 200; // rows: the whole tier derives a limit past the ceiling
  const small = 116;
  const mode = (...argv: string[]) => planFor(small, names, SPEC_PROJECTS, argv, undefined, undefined, () => undefined).mode;
  const refused = (...argv: string[]) => expect(() => planFor(big, names, SPEC_PROJECTS, argv, undefined)).toThrow(/Shard it: run one browser project at a time/);
  const notRefused = (...argv: string[]) => expect(() => planFor(big, names, SPEC_PROJECTS, argv, undefined)).not.toThrow();
  it('a value that looks like --list is a value: the line is a RUN, derived, and past the ceiling it is refused', () => {
    for (const argv of [['--output', '--list'], ['-g', '--list'], ['--grep', '--list'], ['--grep-invert', '--list'], ['-G', '--list'], ['--reporter', '--list'], ['--project', '--list'], ['--output=--list'], ['--shard', '--list'], ['-c', '--list'], ['-xg', '--list'], ['-g--list']]) {
      expect(mode(...argv), argv.join(' ')).toBe('derived');
      refused(...argv);
    }
  });
  it('a value that looks like an interactive flag is a value: the derived limit, not the ceiling', () => {
    for (const argv of [['--output', '--headed'], ['-g', '--debug'], ['--grep', '--ui'], ['--reporter', '--headed']]) {
      expect(mode(...argv), argv.join(' ')).toBe('derived');
      refused(...argv);
    }
  });
  it('the real listings stay listings, and are never refused', () => {
    for (const argv of [['--list'], ['--list', '--project=wide'], ['-g', 'foo', '--list'], ['--output', 'out', '--list'], ['--project', 'wide', '--list'], ['--debug', '--list'], ['-xg', 'foo', '--list'], ['--only-changed', '--list'], ['--list', 'rows.spec.ts']]) {
      expect(mode(...argv), argv.join(' ')).toBe('listing');
      notRefused(...argv);
    }
  });
  it('an optional value takes the next word only when it is not an option; the real interactive flags are still interactive', () => {
    expect(mode('--only-changed', '--list')).toBe('listing');
    expect(mode('--only-changed', 'main', '--list')).toBe('listing');
    expect(mode('--debug', 'cli')).toBe('ceiling');
    expect(mode('--headed')).toBe('ceiling');
    expect(mode('-x', '--headed')).toBe('ceiling');
    expect(mode('--output', 'out', '--ui')).toBe('ceiling');
    expect(mode('--ui-port', '0')).toBe('ceiling');
  });
  it('an option the table does not know makes the line a plain run: never a listing, never interactive (the plan is then derived, or scaled, and refused past the ceiling)', () => {
    for (const argv of [['--no-such-option', '--list'], ['--list', '--no-such-option'], ['--list=1'], ['-p', 'wide', '--list'], ['--list', '-q'], ['-xq', '--list']]) {
      expect(mode(...argv), argv.join(' ')).toBe('derived');
      refused(...argv);
    }
    for (const argv of [['--no-such-option', '--headed'], ['--headed', '--no-such-option'], ['-z', '--debug']]) {
      expect(mode(...argv), argv.join(' ')).toBe('derived');
      refused(...argv);
    }
    expect(mode('--no-such-option', '--workers=1', '--list')).toBe('scaled');
  });
  it('nothing after a bare -- is an option; a word consumed by --project (variadic) is a project, not an option', () => {
    expect(mode('--', '--list')).toBe('derived');
    expect(mode('-g', 'x', '--', '--list')).toBe('derived');
    expect(scanArgv(['--project', '--list']).options).toEqual([{ name: '--project', value: '--list' }]);
    expect(projectsFromArgv(['--project', '--list'])).toEqual(['--list']);
    expect(projectsFromArgv(['--project', 'a', 'b', '--list', 'c'])).toEqual(['a', 'b']);
    expect(projectsFromArgv(['--project=a', 'b'])).toEqual(['a']);
    expect(selectionFromArgv(['--project', '--list'], names)).toMatchObject({ selected: [], resolved: false, listOnly: false });
  });
});
