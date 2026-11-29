// The ONE list of checks the shipped components are known to fail, each with its row and its reason. EMPTY is the goal.
// An entry turns ONE (check, component, row) from red into a counted, named debt: the spec still measures it, and the test passes only
// while the measurement still fails. If the component is fixed the measurement passes, the entry is STALE and the test fails
// until the entry is deleted: the list can only shrink honestly. An entry for a row that does not exist fails the unit test (test/known-failures.test.ts).
// Fields: `check` which check, `component` and `row` (the row's address: its state text as a slug, see src/routes.ts), `reason` what was measured and why it is
// accepted today, `match` the PROBLEM TEXTS the entry excuses (patterns over the lines the probe reports, with the measured numbers in them) and, when a check runs
// in more than one project, `projects` the ones it applies to. An entry excuses exactly what it names: EVERY problem reported for the row must match a pattern of
// some entry, so a second, different failure in the same row fails the test naming it; an entry none of whose patterns matched a problem is stale (see judge.ts).

export const CHECKS = ['focus', 'rtl', 'target-size', 'forced-colors', 'reduced-motion'] as const;
export type Check = (typeof CHECKS)[number];

export interface KnownFailure {
  readonly check: Check;
  readonly component: string;
  readonly row: string;
  readonly reason: string;
  readonly match: readonly RegExp[];
  /** Absent: every project that runs the check. Present: only these (a project name from constants.ts). */
  readonly projects?: readonly string[];
}

const SWITCH_RTL =
  'the checked thumb overshoots its track under dir=rtl: it sits 36.0 px right of the track centre (the track is 48 px wide) where the mirror of ltr (12.0 px right) is 12.0 px left. ' +
  'Cause measured in the built stylesheet: the production build compiles the rule `.thumb:dir(rtl)` into `:is(:lang(ae),:lang(ar),...,:lang(yi))`, so the mirrored translation applies only when the page says an RTL language, not when it says dir=rtl (here lang=en)';

// What the probe reports for the checked switch under dir=rtl today: the thumb 36.0 px right of the track centre (ltr: 12.0), so it leaves the 48 px track and has not moved to the opposite edge.
const SWITCH_RTL_PROBLEMS: readonly RegExp[] = [
  /^rtl: the checked thumb sits 36\.0 px from the track centre, expected toward the left edge$/,
  /^rtl: the thumb leaves its track$/,
  /^the checked thumb did not move to the opposite edge: 12\.0 px under ltr, 36\.0 px under rtl$/,
];

export const KNOWN_FAILURES: readonly KnownFailure[] = [
  { check: 'rtl', component: 'Switch', row: 'on', reason: SWITCH_RTL, match: SWITCH_RTL_PROBLEMS, projects: ['narrow'] },
  { check: 'rtl', component: 'Switch', row: 'disabled-and-on', reason: SWITCH_RTL, match: SWITCH_RTL_PROBLEMS, projects: ['narrow'] },
];
