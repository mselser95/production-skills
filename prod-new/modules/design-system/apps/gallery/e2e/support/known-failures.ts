// The ONE list of checks the shipped components are known to fail, each with its row and its reason. EMPTY is the goal.
// An entry turns ONE (check, component, row) from red into a counted, named debt: the spec still measures it, and the test passes only
// while the measurement still fails. If the component is fixed the measurement passes, the entry is STALE and the test fails
// until the entry is deleted: the list can only shrink honestly. An entry for a row that does not exist fails the unit test (test/known-failures.test.ts).
// Fields: `check` which check, `component` and `row` (the row's address: its state text as a slug, see src/routes.ts), `reason` what was measured and why it is accepted today.

export const CHECKS = ['focus', 'rtl', 'target-size', 'forced-colors', 'reduced-motion'] as const;
export type Check = (typeof CHECKS)[number];

export interface KnownFailure {
  readonly check: Check;
  readonly component: string;
  readonly row: string;
  readonly reason: string;
}

const SWITCH_RTL =
  'the checked thumb overshoots its track under dir=rtl: it sits 36.0 px right of the track centre (the track is 48 px wide) where the mirror of ltr (12.0 px right) is 12.0 px left. ' +
  'Cause measured in the built stylesheet: the production build compiles the rule `.thumb:dir(rtl)` into `:is(:lang(ae),:lang(ar),...,:lang(yi))`, so the mirrored translation applies only when the page says an RTL language, not when it says dir=rtl (here lang=en)';

export const KNOWN_FAILURES: readonly KnownFailure[] = [
  { check: 'rtl', component: 'Switch', row: 'on', reason: SWITCH_RTL },
  { check: 'rtl', component: 'Switch', row: 'disabled-and-on', reason: SWITCH_RTL },
];
