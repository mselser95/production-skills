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

/** The derived limit for `tests` tests, before the environment and the ceiling: BASE_MS + tests x PER_TEST_MS / WORKERS, rounded up to a whole millisecond. */
export function derive(tests: number): number {
  return Math.ceil(BASE_MS + (tests * PER_TEST_MS) / WORKERS);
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
        `Shard it: run one browser project at a time (the runner's --project=<name>, each piece is bounded by its own derived limit), and make the CI job a matrix over the projects (README, "The time limit").`,
    );
  }
  const env = envMs === undefined || envMs.trim() === '' ? NaN : Number(envMs);
  const ms = Number.isFinite(env) && env > 0 ? Math.min(env, derivedMs) : derivedMs;
  return { ms, derivedMs };
}

/** The per-spec shape of the tier: how many tests a spec file makes, per manifest row and once per project. Counted by the specs; the runner's `--list` is the check (the suite). */
export const SPEC_SHAPE: Readonly<Record<string, { readonly perRow: number; readonly fixed: number }>> = {
  'rows.spec.ts': { perRow: 1, fixed: 0 },
  'focus.spec.ts': { perRow: 1, fixed: 0 },
  'rtl.spec.ts': { perRow: 1, fixed: 0 },
  'media.spec.ts': { perRow: 1, fixed: 1 },
  'index.spec.ts': { perRow: 0, fixed: 2 },
};

/**
 * The number of tests the given projects run, from the row count: each spec runs in every project unless `specProjects` names it, then only in those it lists.
 * `projects` is every project of the tier, `selected` the ones the command line asked for (all of them when it asked for none); a name that is not a project is refused.
 */
export function testsFor(rows: number, projects: readonly string[], specProjects: Readonly<Record<string, readonly string[]>>, selected: readonly string[] = []): number {
  if (!Number.isInteger(rows) || rows < 0) throw new Error(`the row count is not a non-negative integer (${String(rows)})`);
  const unknown = selected.filter((p) => !projects.includes(p));
  if (unknown.length > 0) throw new Error(`unknown project(s) ${unknown.map((p) => JSON.stringify(p)).join(', ')}; the tier's projects are ${projects.join(', ')}`);
  const run = selected.length === 0 ? projects : projects.filter((p) => selected.includes(p));
  let n = 0;
  for (const p of run) {
    for (const [spec, shape] of Object.entries(SPEC_SHAPE)) {
      const only = specProjects[spec];
      if (only === undefined || only.includes(p)) n += shape.perRow * rows + shape.fixed;
    }
  }
  return n;
}

/** The project names asked for on a runner command line: `--project=a`, `--project a b` (the option takes every following word that is not an option), `-p a`. */
export function projectsFromArgv(argv: readonly string[]): string[] {
  const out: string[] = [];
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i] ?? '';
    if (a.startsWith('--project=')) out.push(a.slice('--project='.length));
    else if (a === '--project' || a === '-p') {
      for (let j = i + 1; j < argv.length && !(argv[j] ?? '').startsWith('-'); j++) out.push(argv[j] ?? '');
    }
  }
  return out;
}
