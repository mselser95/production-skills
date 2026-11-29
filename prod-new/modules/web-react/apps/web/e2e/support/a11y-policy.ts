// The accessibility policy, in ONE file: the tag set the scan runs, the ONE table of exceptions, and the pure function that turns a
// scan's raw results into problems. Nothing here imports the scan library (a11y.ts does), so the self-test can feed it made-up results.
//
// The scan fails on `violations` (a rule's check failed on an element) AND on `incomplete` (the engine could not decide, for example a
// text colour over a background it cannot compute). Both fail unless an exception below names them. Every exception is:
//   rule      the rule id, exactly as the engine reports it
//   kind      'violation' or 'incomplete'
//   reason    why it is accepted today (a debt note, not a justification forever)
//   states    the `settled(page, label)` labels it applies to (never "all states")
//   selector  the engine's own target for the element, joined with ' >> ' for frames and shadow roots
//   nodes     how many elements match: COUNTED, so a second element with the same problem is a new finding
//   widths    optional: only at these viewport widths (px)
// An exception that matches a different number of elements than `nodes` in a state it names FAILS (stale or too small: the table can
// only shrink honestly). The final-state check at teardown uses the page's last settled label for matching but never judges staleness.
// There is no per-test opt-out and no rule-disabling anywhere else: the builder's exclusion and disabling methods are refused in every
// file under e2e/ by the hermetic selftest, and a spec that imports the scan library itself is refused by preflight.ts.

/** The WCAG success-criteria levels the scan covers: 2.0 A and AA, 2.1 A and AA, and 2.2 AA (the one 2.2 AA rule the engine ships, `target-size`). */
export const WCAG_TAGS: readonly string[] = ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa', 'wcag22aa'];

export interface Exception {
  readonly rule: string;
  readonly kind: 'violation' | 'incomplete';
  readonly reason: string;
  readonly states: readonly string[];
  readonly selector: string;
  readonly nodes: number;
  readonly widths?: readonly number[];
}

/** The shipped table. EMPTY is the goal. */
export const EXCEPTIONS: readonly Exception[] = [];

export interface RawNode {
  readonly target: readonly unknown[];
  readonly html: string;
}
export interface RawRule {
  readonly id: string;
  readonly impact?: string | null | undefined;
  readonly nodes: readonly RawNode[];
}
export interface RawResults {
  readonly violations: readonly RawRule[];
  readonly incomplete: readonly RawRule[];
}

export interface Context {
  readonly label: string;
  /** The settled label exceptions are matched against (a final-state check passes the page's last one); undefined: no exception applies. */
  readonly state: string | undefined;
  readonly width: number;
  /** True only for a `settled` call: a stale exception is judged there and nowhere else. */
  readonly judgeStale: boolean;
  readonly exceptions: readonly Exception[];
  /** How many findings the message lists (the rest are counted); the self-test raises it. */
  readonly maxListed?: number;
}

const MAX_LISTED = 8;
const MAX_HTML = 160;

export const selectorOf = (n: RawNode): string => n.target.map((t) => (Array.isArray(t) ? (t as unknown[]).join(' >> ') : String(t))).join(' >> ');
const snippet = (html: string): string => {
  const one = html.replace(/\s+/g, ' ').trim();
  return one.length > MAX_HTML ? `${one.slice(0, MAX_HTML)}...` : one;
};

/** The problems a scan's results hold under the exceptions, as printable lines; an empty list means the state is accessible as far as the scan can tell. */
export function evaluate(results: RawResults, ctx: Context): string[] {
  const problems: string[] = [];
  const scoped = ctx.exceptions.filter((e) => ctx.state !== undefined && e.states.includes(ctx.state) && (e.widths === undefined || e.widths.includes(ctx.width)));
  const used = new Map<Exception, number>();
  const findings: string[] = [];
  for (const [kind, rules] of [['violation', results.violations], ['incomplete', results.incomplete]] as const) {
    for (const rule of rules) {
      for (const node of rule.nodes) {
        const sel = selectorOf(node);
        const ex = scoped.find((e) => e.kind === kind && e.rule === rule.id && e.selector === sel);
        if (ex !== undefined) {
          used.set(ex, (used.get(ex) ?? 0) + 1);
          continue;
        }
        findings.push(`  ${rule.id} (${rule.impact ?? 'no impact'}, ${kind}) at ${sel}\n    ${snippet(node.html)}`);
      }
    }
  }
  if (findings.length > 0) {
    const cap = ctx.maxListed ?? MAX_LISTED;
    problems.push(`${findings.length} finding(s)`, ...findings.slice(0, cap), ...(findings.length > cap ? [`  ... and ${findings.length - cap} more`] : []));
  }
  if (ctx.judgeStale) {
    for (const e of scoped) {
      const got = used.get(e) ?? 0;
      if (got !== e.nodes) problems.push(`  stale exception: ${e.rule} (${e.kind}) at ${e.selector} says ${e.nodes} element(s) in this state and ${got} matched: update the table in e2e/support/a11y-policy.ts (${e.reason})`);
    }
  }
  return problems;
}
