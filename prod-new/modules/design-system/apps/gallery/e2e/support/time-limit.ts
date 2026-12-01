// The time limit of the gallery's browser tier, DERIVED from the size of what it runs, and the arithmetic that sizes it. Pure but for ONE thing: no runner import, no file read, no
// environment read (the config passes the environment in), and its only output is the single warning line of a `scaled` run past the ceiling, handed to a `warn` function the caller may replace, so it is unit-tested as a function (test/time-limit.test.ts) and the config is only wiring.
//
//   limit = BASE_MS + tests x PER_TEST_MS / WORKERS      (never more than CEILING_MS: past it the tier REFUSES to start and says it must be sharded)
//
// WHY A FORMULA. The bound used to be a fixed 360 s, derived from a measurement at 271 tests; the row count has since more than quadrupled (931 tests), so
// the constant had no relation to the work and every added component moved the tier nearer to failing on time alone. A tier that fails by timing out teaches
// people to ignore it. The limit now grows with the tests the manifest says will run, and it is still a bound: a hang is ended, and a tier that has outgrown
// one run is refused at the start, not left to fail late.
//
// THE CONSTANTS, each next to the measurement it comes from. Measured on this tier at 931 tests (116 rows, 4 projects), in the runner's own image, one container with 2 CPUs,
// 2 workers, run one project at a time, the host at load average 4 to 8 (a shared machine: the figures are noisy, a run at twice the load is slower in kind):
//   test-seconds (the sum of the test durations of the JSON report): 567 for the whole tier, a mean of 0.61 s a test; by spec and project (mean): rows.spec 0.84 s at 768 px, 0.73 s
//     at 360 px, 0.71 s at 1280 px, 0.44 s at 360 px dark; focus.spec 0.73 s (light) and 0.47 s (dark); rtl.spec 0.46 s; media.spec 0.48 s; the two index tests 0.85 s. The slowest mean is 0.84 s.
//   CPU-seconds (the container's cgroup cpu.stat): 589 in all, 0.63 CPU-s a test (a test is two accessibility scans and a layout probe, and the scans are pinned by the guard).
//   wall: 301 s as four pieces and a total of 4 startups; one piece of 116 tests took 45 to 53 s; 467 tests (the narrow project) took 147 s.
//   a start (config, manifest, the production build of the gallery, the web server, the first browser launch) costs 1.5 s wall and 3.2 CPU-s: the build itself is 65 ms.
//   a loaded host (load average 20 to 200, measured before this change): a run that TIMED OUT at its 360 s limit with 614 of the 931 tests finished. 360 s x 2 workers / 614 finished tests is 1.17 s
//     of worker time per finished test: an ESTIMATE from wall time and a count, not a mean of reported test durations like the 0.61 s above (a run that times out reports no complete set of durations, and
//     its wall includes the start and the tests in flight); read it as the order of magnitude of a heavily loaded host, not as a measured mean.
// PER_TEST_MS is 1.5 times the slowest mean above (0.84 s), a little above that loaded-host estimate: a test may cost a worker about 1.25 s. BASE_MS is 20 times a measured start (1.5 s), because
// a start on a cold CI runner (an empty page cache, an image just pulled) is the part of it that varies most. The limit a given run gets, the test count at which the ceiling trips and the rows that
// remain before it are not written here (a number in a comment is checked by nothing): the suite's HEADROOM line prints them from these constants, and the config writes the applied limit to .e2e-out/applied-limit.json.
//
// WHAT A LIMIT PROMISES. Each run, whole or one piece of a sharded tier, is bounded by ITS OWN derived limit. A host slower than the per-test budget above is red on time in either mode: sharding does not
// make a slow host green. It keeps the tier startable past the ceiling (a piece is smaller than the whole) and lets CI run the pieces in parallel.
import { SPEC_TABLE } from './constants.ts';

export const WORKERS = 2;

/** Everything a run pays once: the pre-flight, the manifest, the production build, the web server's start, the workers' browser launch. */
export const BASE_MS = 30_000;

/** What ONE test is allowed to cost one worker. */
export const PER_TEST_MS = 1_250;

/**
 * The most the derived limit may be, whatever the size: the CI job that runs the tier has a 15-minute timeout in all, of which the checkout, the pnpm install,
 * the stylesheet build and the type check take a few; 12 minutes for the run leaves them three. The count of tests at which the ceiling is reached is the tripwire (`largestSingleRunTests`, printed by the suite's HEADROOM line). A tier whose derived limit passes it is refused at the start.
 */
export const CEILING_MS = 720_000;

export interface Limit {
  /** The global time limit to give the runner, in ms. */
  readonly ms: number;
  /** The limit the size alone derives (before the environment lowered it). */
  readonly derivedMs: number;
}

/** The derived limit for `tests` tests, before the environment and the ceiling: BASE_MS + tests x PER_TEST_MS / workers (the config's WORKERS unless a command line asks for fewer), rounded up to a whole millisecond. */
export function derive(tests: number, workers: number = WORKERS): number {
  return Math.ceil(BASE_MS + (tests * PER_TEST_MS) / workers);
}

/** The largest test count whose derived limit still fits the ceiling: the count at which the tier trips and must be sharded is this plus one. */
export function largestSingleRunTests(): number {
  return Math.floor(((CEILING_MS - BASE_MS) * WORKERS) / PER_TEST_MS);
}

/** True when `tests` tests fit one run under the ceiling. */
export function fitsOneRun(tests: number): boolean {
  return Number.isInteger(tests) && tests >= 0 && derive(tests) <= CEILING_MS;
}

/**
 * The limit for a run of `tests` tests. `envMs` is the raw text of E2E_GLOBAL_TIMEOUT_MS (or undefined): it may only LOWER the derived limit, a value that is not a
 * positive finite number, or that is not lower, is ignored. A count that is not a non-negative integer is refused (a count nobody computed must not become a limit), and so is
 * one whose derived limit passes the ceiling: the message says the tier has outgrown one run and must be sharded.
 */
export function limitFor(tests: number, envMs: string | undefined): Limit {
  if (!Number.isInteger(tests) || tests < 0) throw new Error(`the tier's test count is not a non-negative integer (${String(tests)}): no time limit can be derived from it`);
  const derivedMs = derive(tests);
  if (derivedMs > CEILING_MS) {
    throw new Error(
      `the browser test tier has outgrown one run: ${tests} tests derive a limit of ${Math.round(derivedMs / 1000)} s, past the ceiling of ${CEILING_MS / 1000} s (at most ${largestSingleRunTests()} tests fit). ` +
        `Shard it: run one browser project at a time (the runner's --project=<name>; each piece is bounded by its own derived limit). Locally, the suite does it with GALLERY_TIER_SHARDED=1 (scripts/tests/ds-gallery-selftest.sh with GALLERY_LIVE=1) ` +
        `and checks that the union of the pieces is the manifest's set; by hand, run \`playwright test --project=<name>\` once per project. In CI the monorepo's CI must run this tier per project (a matrix over the projects): one job cannot hold it. See the README, "The time limit".`,
    );
  }
  const env = envMs === undefined || envMs.trim() === '' ? NaN : Number(envMs);
  const ms = Number.isFinite(env) && env > 0 ? Math.min(env, derivedMs) : derivedMs;
  return { ms, derivedMs };
}

/**
 * The number of tests the given projects run, from the row count and the ONE spec table (constants.ts): each spec makes `perRow` titles per row and its `fixed` titles once, in every
 * project unless `specProjects` names it, then only in those it lists (the config passes SPEC_PROJECTS, which is derived from the table; a test may pass its own).
 * `projects` is every project of the tier, `selected` the ones the command line asked for (all of them when it asked for none); a name that is not a project is refused.
 */
export function testsFor(rows: number, projects: readonly string[], specProjects: Readonly<Record<string, readonly string[]>>, selected: readonly string[] = []): number {
  if (!Number.isInteger(rows) || rows < 0) throw new Error(`the row count is not a non-negative integer (${String(rows)})`);
  const unknown = selected.filter((p) => !projects.includes(p));
  if (unknown.length > 0) throw new Error(`unknown project(s) ${unknown.map((p) => JSON.stringify(p)).join(', ')}; the tier's projects are ${projects.join(', ')}`);
  const run = selected.length === 0 ? projects : projects.filter((p) => selected.includes(p));
  let n = 0;
  for (const p of run) {
    for (const [spec, shape] of Object.entries(SPEC_TABLE)) {
      const only = specProjects[spec];
      if (only === undefined || only.includes(p)) n += shape.perRow.length * rows + shape.fixed.length;
    }
  }
  return n;
}

// THE RUNNER'S OPTION TABLE, transcribed from the help of the runner's test command, of the installed runner (version 1.65.1; the unit test holds the help text and the suite's live part
// compares the real one, so an upgrade that adds an option turns them red). The command line is parsed by commander, and what it does with an option decides what a token IS:
//   - an option that REQUIRES a value takes the next word whatever it looks like (`--output --list` runs the tier into a directory named `--list`);
//   - an option with an OPTIONAL value takes the next word only when it does not start with `-`;
//   - a boolean takes none; `--name=value` is a value only for the two kinds above (`--list=x` is an unknown option);
//   - `--project` is variadic: after its value it takes every following word that does not start with `-`; and `--` ends the options.
// So `--list`, `--headed`... mean something ONLY in option position. A token this table does not know leaves the arity of what follows unknown: the line is then read as a plain RUN (never a listing, never interactive).
/** Every option that takes a value (required or optional), long name and short flag. */
export const VALUE_OPTIONS: ReadonlySet<string> = new Set([
  '--add-reporter', '--browser', '-c', '--config', '--debug', '-g', '--grep', '-G', '--grep-invert', '--global-timeout', '-j', '--workers', '--last-failed-file', '--max-failures',
  '--only-changed', '--output', '--project', '--repeat-each', '--reporter', '--retries', '--run-agents', '--shard', '--shuffle', '--test-list', '--test-list-invert', '--timeout',
  '--trace', '--tsconfig', '-u', '--update-snapshots', '--ui-host', '--ui-port', '--update-source-method',
]);
/** The subset of `VALUE_OPTIONS` whose value is optional (`[mode]`, `[ref]`, `[seed]` in the help). */
export const OPTIONAL_VALUE_OPTIONS: ReadonlySet<string> = new Set(['--debug', '--only-changed', '--shuffle', '-u', '--update-snapshots']);
/** Every option that takes no value. */
export const BOOLEAN_OPTIONS: ReadonlySet<string> = new Set([
  '--fail-on-flaky-tests', '--forbid-only', '--fully-parallel', '--headed', '--ignore-snapshots', '--last-failed', '--list', '--no-deps', '--pass-with-no-tests', '--quiet', '--ui', '-x', '-h', '--help',
]);
/** The short flags of the table and the long option each one is. */
export const SHORT_TO_LONG: Readonly<Record<string, string>> = { '-c': '--config', '-g': '--grep', '-G': '--grep-invert', '-j': '--workers', '-u': '--update-snapshots', '-h': '--help' };
/** The options whose value is variadic (`<name...>` in the help): after the value they take every following word that is not an option. */
export const VARIADIC_OPTIONS: ReadonlySet<string> = new Set(['--project']);

export interface ArgvOption {
  /** The option's long name (a short flag is mapped to it; `-x` has none and keeps its own name). */
  readonly name: string;
  /** The value: a string; `null` = the option takes one and the line has none; `undefined` = the option takes no value. */
  readonly value: string | null | undefined;
}
export interface ArgvScan {
  readonly options: readonly ArgvOption[];
  /** True when a word in option position is not in the table (so what follows it cannot be classified). */
  readonly unknown: boolean;
}

const looksLikeOption = (w: string): boolean => w.length > 1 && w.startsWith('-');

/** Reads a runner command line the way the runner does (see the table above): the options in option position, with their values. Words consumed as a value, positional words and everything after a bare `--` are never options. */
export function scanArgv(argv: readonly string[]): ArgvScan {
  const options: ArgvOption[] = [];
  let unknown = false;
  let variadic: string | null = null;
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i] ?? '';
    if (a === '--') break;
    if (variadic !== null && !looksLikeOption(a)) {
      options.push({ name: variadic, value: a });
      continue;
    }
    variadic = null;
    if (!looksLikeOption(a)) continue; // a test filter
    const take = (name: string): string | null => {
      // a required value is the next word whatever it looks like; an optional one only when it is not an option; the end of the line gives none
      const next = argv[i + 1];
      if (next === undefined) return null;
      if (OPTIONAL_VALUE_OPTIONS.has(name) && looksLikeOption(next)) return null;
      i++;
      return next;
    };
    if (a.startsWith('--')) {
      const eq = a.indexOf('=');
      const flag = eq === -1 ? a : a.slice(0, eq);
      if (VALUE_OPTIONS.has(flag)) {
        const long = SHORT_TO_LONG[flag] ?? flag;
        if (eq !== -1) options.push({ name: long, value: a.slice(eq + 1) });
        else {
          options.push({ name: long, value: take(flag) });
          if (VARIADIC_OPTIONS.has(long)) variadic = long;
        }
      } else if (eq === -1 && BOOLEAN_OPTIONS.has(flag)) options.push({ name: SHORT_TO_LONG[flag] ?? flag, value: undefined });
      else unknown = true;
      continue;
    }
    // short flags, as commander reads them: `-j2`, `-xj2`, `-g foo`, `-xg foo`; a boolean flag is followed by the rest of the word read as flags again
    let rest = a.slice(1);
    while (rest !== '') {
      const flag = `-${rest[0] ?? ''}`;
      const name = SHORT_TO_LONG[flag] ?? flag;
      if (VALUE_OPTIONS.has(flag)) {
        options.push({ name, value: rest.length > 1 ? rest.slice(1) : take(flag) });
        break;
      }
      if (!BOOLEAN_OPTIONS.has(flag)) {
        unknown = true;
        break;
      }
      options.push({ name, value: undefined });
      rest = rest.slice(1);
    }
  }
  return { options, unknown };
}

/** The project names asked for on a runner command line: `--project=a`, `--project a b` (the option takes every following word that is not an option); repeated options add up. The runner has NO `-p` (it answers `unknown option '-p'` and runs nothing: there is nothing to size). Raw patterns: see `selectionFromArgv`. */
export function projectsFromArgv(argv: readonly string[]): string[] {
  const out: string[] = [];
  for (const o of scanArgv(argv).options) if (o.name === '--project' && typeof o.value === 'string') out.push(o.value);
  return out;
}

/** The runner's own matching of a `--project` pattern: case-insensitive, `*` a wildcard for any run of characters, everything else literal, the whole name. */
export function projectMatcher(pattern: string): RegExp {
  const literal = (part: string): string => part.replace(/[.+?^${}()|[\]\\]/g, '\\$&');
  return new RegExp('^' + pattern.split('*').map(literal).join('.*') + '$', 'i');
}

export interface Selection {
  /** The projects the command line selects, as the tier's own names, in the tier's order; EMPTY when it names none or when a pattern could not be resolved (then the whole tier is meant). */
  readonly selected: string[];
  /** False when a `--project` pattern matched no project (the runner will refuse such a line itself; the config does not guess, it takes the whole tier's limit, which is the larger). */
  readonly resolved: boolean;
  /** The workers the line asks for, at most the config's WORKERS (more workers than the config's only make the run faster, the limit does not follow them up). A value that is not a whole number (a percentage, a missing value) is `unmodelled`, not a count. */
  readonly workers: number;
  /** Why the cost of a test on this line cannot be modelled (a workers value that is not a whole number, `--trace` other than off), or undefined. Such a run gets the ceiling: the failure to resolve must never make the limit SMALLER than what will really run. */
  readonly unmodelled: string | undefined;
  /** `--repeat-each`: every test runs this many times. */
  readonly repeat: number;
  /** `--debug`, `--ui`, `--headed`: a person drives the run, the cost of a test is not the batch's. */
  readonly interactive: boolean;
  /** `--list`: the runner only lists the tests and runs none (no browser, no web server), so no time limit is meaningful for the line. Only a `--list` in OPTION position counts (not a value of another option, not after `--`), never on a line with an option the table does not know, and never on a line with a UI option (`--ui`, `--ui-host h`, `--ui-port n`): the runner enters UI mode before it reads --list, so that line is interactive. */
  readonly listOnly: boolean;
}

const INTERACTIVE: ReadonlySet<string> = new Set(['--debug', '--ui', '--headed', '--ui-host', '--ui-port']);

/** Reads the options of a runner command line that change which tests run or what a test costs. Filters that only SHRINK the run (-g, files, --shard, --last-failed) are not read: the limit then stays the larger, which is safe. */
export function selectionFromArgv(argv: readonly string[], projects: readonly string[]): Selection {
  const patterns = projectsFromArgv(argv);
  const picked = new Set<string>();
  let resolved = true;
  for (const pattern of patterns) {
    const re = projectMatcher(pattern);
    const hits = projects.filter((p) => re.test(p));
    if (hits.length === 0) resolved = false;
    for (const h of hits) picked.add(h);
  }
  let workers = WORKERS;
  let repeat = 1;
  let unmodelled: string | undefined;
  const scan = scanArgv(argv);
  // the LAST occurrence of an option wins, as it does in the runner. `undefined` = the option is not on the line, `null` = it is there with no value.
  const valueOf = (long: string): string | null | undefined => {
    let found: string | null | undefined;
    for (const o of scan.options) if (o.name === long) found = o.value ?? null;
    return found;
  };
  // WHEN UNSURE, IT IS A RUN: a word in option position that the table does not know leaves the arity of everything after it open, so such a line is never a listing and never interactive (a run gets the refusal past the ceiling).
  const interactive = !scan.unknown && scan.options.some((o) => INTERACTIVE.has(o.name));
  // the runner's `runTests` (testActions.js, 1.65.1: `if (opts.ui || opts.uiHost || opts.uiPort)`) enters UI mode BEFORE it looks at --list: a UI option (`--ui`; `--ui-host`/`--ui-port` with a non-empty value) pre-empts the listing, the line is the interactive run it is. `--headed`, `--debug` and `--last-failed` do not pre-empt it.
  const pre = scan.options.some((o) => o.name === '--ui' || ((o.name === '--ui-host' || o.name === '--ui-port') && typeof o.value === 'string' && o.value !== ''));
  const listOnly = !scan.unknown && !pre && scan.options.some((o) => o.name === '--list');
  const w = valueOf('--workers');
  if (w !== undefined) {
    if (w !== null && /^[1-9][0-9]*$/.test(w)) workers = Math.min(Number(w), WORKERS);
    else unmodelled = `--workers ${w === null ? '(no value)' : JSON.stringify(w)} is not a whole number of workers (a percentage depends on a core count this limit cannot know)`;
  }
  const r = valueOf('--repeat-each');
  if (r !== undefined && r !== null && /^[1-9][0-9]*$/.test(r)) repeat = Number(r);
  const tr = valueOf('--trace');
  if (tr !== undefined && tr !== 'off') unmodelled = `--trace ${tr === null ? '(no value)' : JSON.stringify(tr)}: tracing slows every test and is not modelled`;
  return { selected: resolved ? projects.filter((p) => picked.has(p)) : [], resolved, workers, repeat, interactive, listOnly, unmodelled };
}

export interface Plan extends Limit {
  /** The tests the limit was sized for (repeats included). */
  readonly tests: number;
  readonly selected: readonly string[];
  /** `derived`: the size's own limit (the default shape of a run, and the only shape the tier REFUSES for outgrowing one run); `scaled`: the size's limit with fewer workers and repeats counted, held to the ceiling instead of refused
   * (a person's odd run is not the CI tier; when the derived limit is past the ceiling, one warning line says the run is likely to time out); `ceiling`: an interactive run (--debug, --ui, --headed) or one that slows tests in a way that is not modelled (a workers value that is not a whole number, --trace other than off, PWDEBUG set), where the derived limit is DISABLED in favour of the ceiling;
   * `listing`: a line with `--list`, which runs no test: no limit is meaningful, the ceiling is applied (never refused, however large the selection), and `tests` is still the size of the selection. */
  readonly mode: 'derived' | 'scaled' | 'ceiling' | 'listing';
  readonly why: string;
}

/**
 * Whether PWDEBUG puts the runner in debug mode, as the INSTALLED runner decides it (`debugMode()` in the core package of the runner, version 1.65.1): the variable unset or empty is off,
 * `0` and `false` (exactly, lower case, not trimmed) are off, anything else (`1`, `console`, `inspector`, `true`, ...) is on. Matched here exactly. The runner also falls back to the package-manager variables
 * `npm_config_pwdebug` and `npm_package_config_pwdebug` when PWDEBUG itself is unset; the config passes PWDEBUG alone, so a debug mode switched on through those is not seen here (a rare route, not modelled).
 */
export function pwdebugOn(value: string | undefined): boolean {
  return value !== undefined && value !== '' && value !== '0' && value !== 'false';
}

const lowered = (envMs: string | undefined, ms: number): number => {
  const env = envMs === undefined || envMs.trim() === '' ? NaN : Number(envMs);
  return Number.isFinite(env) && env > 0 ? Math.min(env, ms) : ms;
};

/** The limit the config applies to a run, from the manifest's row count and the command line (see `selectionFromArgv`, `Plan`). Throws only for the default shape of a run (never a listing) that has outgrown one run. */
export function planFor(rows: number, projects: readonly string[], specProjects: Readonly<Record<string, readonly string[]>>, argv: readonly string[], envMs: string | undefined, pwdebug?: string, warn: (line: string) => void = (line) => console.warn(line)): Plan {
  const sel = selectionFromArgv(argv, projects);
  const base = testsFor(rows, projects, specProjects, sel.selected);
  const where = sel.resolved ? (sel.selected.length === 0 ? 'the whole tier' : sel.selected.join(', ')) : 'the whole tier (a --project pattern matched no project: the full limit, the runner refuses the line itself)';
  if (sel.listOnly) {
    // a listing starts no browser and runs no test: nothing is timed, so nothing is refused, whatever the selection (the sharded suite lists the whole tier this way) and the harmless ceiling is applied. The size is still reported, with the workers and repeats of the line.
    const tests = base * sel.repeat;
    return { ms: CEILING_MS, derivedMs: derive(tests, sel.workers), tests, selected: sel.selected, mode: 'listing', why: `a listing (--list) runs no test, so no limit is derived and the ceiling applies; ${where}` };
  }
  const unmodelled = sel.interactive ? 'interactive run (--debug, --ui or --headed)' : sel.unmodelled ?? (pwdebugOn(pwdebug) ? 'PWDEBUG is set' : undefined);
  if (unmodelled !== undefined) {
    const ms = lowered(envMs, CEILING_MS);
    return { ms, derivedMs: derive(base), tests: base, selected: sel.selected, mode: 'ceiling', why: `${unmodelled}: the derived limit is disabled, the ceiling applies; ${where}` };
  }
  const tests = base * sel.repeat;
  if (sel.workers === WORKERS && sel.repeat === 1) {
    const l = limitFor(tests, envMs);
    return { ...l, tests, selected: sel.selected, mode: 'derived', why: where };
  }
  const derivedMs = derive(tests, sel.workers);
  if (CEILING_MS < derivedMs) {
    // not refused (a person's odd run is not the CI tier) and the ceiling is not raised: but the limit is KNOWINGLY too small for the work, so the run is likely to time out, and that is said once, here
    warn(
      `WARNING (browser test tier): this run (${where}, ${sel.workers} worker(s), each test ${sel.repeat} time(s), ${tests} tests) derives a limit of ${Math.round(derivedMs / 1000)} s, but the ceiling of ${CEILING_MS / 1000} s is what is applied: ` +
        `the run is likely to time out. Run it per project instead (--project=<name>, once per project: each piece is bounded by its own derived limit).`,
    );
  }
  return { ms: lowered(envMs, Math.min(derivedMs, CEILING_MS)), derivedMs, tests, selected: sel.selected, mode: 'scaled', why: `${where}, ${sel.workers} worker(s), each test ${sel.repeat} time(s)` };
}
