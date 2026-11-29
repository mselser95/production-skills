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

const CARD_BUTTON =
  'the row puts a native, unstyled button inside the card as its content (it is not a component of the package): the browser default draws it 54.5 x 21.0 CSS px, below 24 x 24. ' +
  'The defect is in the row, which lives in packages/ui/test/rows and is not the gallery to change: the row should render the package button, or give its native one a size';

const CARD_BUTTON_PROBLEMS: readonly RegExp[] = [/^button\[type=button\]: the click target \(button\[type=button\]\) is 54\.5\d x 21\.00 CSS px, below 24 x 24$/];

export const KNOWN_FAILURES: readonly KnownFailure[] = [
  { check: 'target-size', component: 'Card', row: 'a-control-inside-with-a-caller-class', reason: CARD_BUTTON, match: CARD_BUTTON_PROBLEMS },
];
