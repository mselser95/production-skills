// The ONE list of checks the shipped components are known to fail, each with its row and its reason. EMPTY is the goal.
// An entry turns ONE (check, component, row) from red into a counted, named debt: the spec still measures it, and the test passes only
// while the measurement still fails. If the component is fixed the measurement passes, the entry is STALE and the test fails
// until the entry is deleted: the list can only shrink honestly. A row that does not exist cannot be excused: the entry's test never runs, and the suite pins the list's size.
// Fields: `check` which check, `component` and `row` (the row's address: its state text as a slug, see src/routes.ts), `reason` what was measured and why it is
// accepted today, `match` the PROBLEM TEXTS the entry excuses (patterns over the lines the probe reports, with the measured numbers in them) and, when a check runs
// in more than one project, `projects` the ones it applies to. An entry excuses exactly what it names: EVERY problem reported for the row must match a pattern of
// some entry, so a second, different failure in the same row fails the test naming it; an entry none of whose patterns matched a problem is stale (see judge.ts).

export const CHECKS = ['focus', 'rtl', 'containment', 'target-size', 'forced-colors', 'reduced-motion'] as const;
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

export const KNOWN_FAILURES: readonly KnownFailure[] = [];

/**
 * The size the list is PINNED to. The browser tier's config checks this at load (known-failures-check.ts) against the list's VALUE, however its entries are built, and
 * refuses to start when the two disagree: growing the list is a deliberate edit of both lines. The suite reads this line too, as an early warning only.
 */
export const KNOWN_FAILURES_PINNED = 0;
