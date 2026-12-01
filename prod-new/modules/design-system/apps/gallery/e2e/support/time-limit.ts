// The time limit of the gallery's browser tier, DERIVED from the size of what it runs, and the arithmetic that sizes it. Pure: no runner import, no file read, no
// environment read (the config passes the environment in), so it is unit-tested as a function (test/time-limit.test.ts) and the config is only wiring.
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
//   a loaded host (load average 20 to 200, measured before this change): 614 of the 931 tests finished in 360 s, i.e. 0.59 s of wall a test, 1.17 s a test and worker.
// PER_TEST_MS is 1.5 times the slowest mean above (0.84 s), which is also 1.07 times the loaded-host figure: a test may cost a worker 1.25 s. BASE_MS is 20 times a measured start (1.5 s), because
// a start on a cold CI runner (an empty page cache, an image just pulled) is the part of it that varies most. At 931 tests the limit is 612 s; on a quiet machine the tier takes about 205 s.
import { SPEC_TABLE } from './constants.ts';

export const WORKERS = 2;

/** Everything a run pays once: the pre-flight, the manifest, the production build, the web server's start, the workers' browser launch. */
export const BASE_MS = 30_000;

/** What ONE test is allowed to cost one worker. */
export const PER_TEST_MS = 1_250;

/**
 * The most the derived limit may be, whatever the size: the CI job that runs the tier has a 15-minute timeout in all, of which the checkout, the pnpm install,
 * the stylesheet build and the type check take a few; 12 minutes for the run leaves them three. At 1250 ms a test the ceiling is reached at 1105 tests (about 137 rows): the tripwire. A tier whose derived limit passes it is refused at the start.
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

/** The project names asked for on a runner command line: `--project=a`, `--project a b` (the option takes every following word that is not an option), `-p a`; repeated options add up. Raw patterns: see `selectionFromArgv`. */
export function projectsFromArgv(argv: readonly string[]): string[] {
  const out: string[] = [];
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i] ?? '';
    if (a === '--') break;
    if (a.startsWith('--project=')) out.push(a.slice('--project='.length));
    else if (a === '--project' || a === '-p') {
      for (let j = i + 1; j < argv.length && !(argv[j] ?? '').startsWith('-'); j++) out.push(argv[j] ?? '');
    }
  }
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
  /** The workers the line asks for, at most the config's WORKERS (more workers than the config's only make the run faster, the limit does not follow them up); 1 for a value that is not a whole number (a percentage: the slowest reading). */
  readonly workers: number;
  /** `--repeat-each`: every test runs this many times. */
  readonly repeat: number;
  /** `--debug`, `--ui`, `--headed`: a person drives the run, the cost of a test is not the batch's. */
  readonly interactive: boolean;
}

const INTERACTIVE = /^--(debug|ui|headed|ui-host|ui-port)(=.*)?$/;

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
  let interactive = false;
  const value = (i: number, a: string, long: string, short?: string): string | undefined => {
    if (a.startsWith(`${long}=`)) return a.slice(long.length + 1);
    if (a === long || (short !== undefined && a === short)) return argv[i + 1];
    return undefined;
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i] ?? '';
    if (a === '--') break;
    if (INTERACTIVE.test(a)) interactive = true;
    const w = value(i, a, '--workers', '-j');
    if (w !== undefined) workers = /^[1-9][0-9]*$/.test(w) ? Math.min(Number(w), WORKERS) : 1;
    const r = value(i, a, '--repeat-each');
    if (r !== undefined && /^[1-9][0-9]*$/.test(r)) repeat = Number(r);
  }
  return { selected: resolved ? projects.filter((p) => picked.has(p)) : [], resolved, workers, repeat, interactive };
}

export interface Plan extends Limit {
  /** The tests the limit was sized for (repeats included). */
  readonly tests: number;
  readonly selected: readonly string[];
  /** `derived`: the size's own limit (the default shape of a run, and the only shape the tier REFUSES for outgrowing one run); `scaled`: the size's limit with fewer workers and repeats counted, held to the ceiling instead of refused
   * (a person's odd run is not the CI tier); `ceiling`: an interactive run (--debug, --ui, --headed), where the derived limit is DISABLED in favour of the ceiling. */
  readonly mode: 'derived' | 'scaled' | 'ceiling';
  readonly why: string;
}

const lowered = (envMs: string | undefined, ms: number): number => {
  const env = envMs === undefined || envMs.trim() === '' ? NaN : Number(envMs);
  return Number.isFinite(env) && env > 0 ? Math.min(env, ms) : ms;
};

/** The limit the config applies to a run, from the manifest's row count and the command line (see `selectionFromArgv`, `Plan`). Throws only for the default shape of a run that has outgrown one run. */
export function planFor(rows: number, projects: readonly string[], specProjects: Readonly<Record<string, readonly string[]>>, argv: readonly string[], envMs: string | undefined): Plan {
  const sel = selectionFromArgv(argv, projects);
  const base = testsFor(rows, projects, specProjects, sel.selected);
  const where = sel.resolved ? (sel.selected.length === 0 ? 'the whole tier' : sel.selected.join(', ')) : 'the whole tier (a --project pattern matched no project: the full limit, the runner refuses the line itself)';
  if (sel.interactive) {
    const ms = lowered(envMs, CEILING_MS);
    return { ms, derivedMs: derive(base), tests: base, selected: sel.selected, mode: 'ceiling', why: `interactive run (--debug, --ui or --headed): the derived limit is disabled, the ceiling applies; ${where}` };
  }
  const tests = base * sel.repeat;
  if (sel.workers === WORKERS && sel.repeat === 1) {
    const l = limitFor(tests, envMs);
    return { ...l, tests, selected: sel.selected, mode: 'derived', why: where };
  }
  const derivedMs = derive(tests, sel.workers);
  return { ms: lowered(envMs, Math.min(derivedMs, CEILING_MS)), derivedMs, tests, selected: sel.selected, mode: 'scaled', why: `${where}, ${sel.workers} worker(s), each test ${sel.repeat} time(s)` };
}
