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
//   schemes   optional: only under these colour schemes ('light' or 'dark'); the flows run under both, so an entry for a problem that exists
//             under one scheme only MUST say which, or it is judged stale (and fails) under the other
// An exception that matches a different number of elements than `nodes` in a state it names FAILS (stale or too small: the table can
// only shrink honestly). An entry whose coordinates do not exist (a state no flow reaches, a width or scheme no project has) is refused when
// the config loads, by `validateExceptions` below, called from preflight.ts: it is a static fact, so no filter, `--list` or file argument
// changes it. An entry for a REAL state that no test of a filtered run reaches is simply not judged in that run; a full run judges it at
// `settled`. The final-state check at teardown uses the page's last settled label for matching but never judges staleness.
// There is no per-test opt-out and no rule-disabling anywhere else: the builder's exclusion and disabling methods are refused in every
// file under e2e/ by the hermetic selftest, and a spec that imports the scan library itself is refused by preflight.ts.

/** The WCAG success-criteria levels the scan covers: 2.0 A and AA, 2.1 A and AA, and 2.2 AA (the one 2.2 AA rule the engine ships, `target-size`). */
export const WCAG_TAGS: readonly string[] = ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa', 'wcag22aa'];

export type Scheme = 'light' | 'dark';

export interface Exception {
  readonly rule: string;
  readonly kind: 'violation' | 'incomplete';
  readonly reason: string;
  readonly states: readonly string[];
  readonly selector: string;
  readonly nodes: number;
  readonly widths?: readonly number[];
  readonly schemes?: readonly Scheme[];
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
  /** The colour scheme the page is rendered under (default light). */
  readonly scheme?: Scheme;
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
  const scoped = ctx.exceptions.filter((e) => ctx.state !== undefined && e.states.includes(ctx.state) && (e.widths === undefined || e.widths.includes(ctx.width)) && (e.schemes === undefined || e.schemes.includes(ctx.scheme ?? 'light')));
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

/** One configured project: the (width, scheme) pair its tests run under. */
export interface KnownProject {
  readonly name: string;
  readonly width: number;
  readonly scheme: Scheme;
}

/** What an exception may name: the `settled` labels the flow specs pass, and the configured projects (an entry's widths and schemes are judged as (width, scheme) pairs). */
export interface KnownCoordinates {
  readonly labels: readonly string[];
  readonly projects: readonly KnownProject[];
}

/**
 * The table's entries that can never apply, as printable lines naming the entry and the valid values; an empty list means every entry applies in at least one state and
 * at least one project. The pair rule: an entry must apply to at least one project (its width is in `widths` or none is given, its scheme is in `schemes` or none is
 * given), and each width and each scheme it names must appear in at least one project it applies to (so `widths: [360, 768], schemes: ['dark']` is refused for the dead 768).
 * An empty `states`, `widths` or `schemes` list is refused: `states` is required and names at least one state; leave `widths` or `schemes` out to apply under every one.
 */
export function validateExceptions(exceptions: readonly Exception[], known: KnownCoordinates): string[] {
  const problems: string[] = [];
  const widths = [...new Set(known.projects.map((p) => p.width))];
  const schemes = [...new Set(known.projects.map((p) => p.scheme))];
  const pairs = known.projects.map((p) => `${p.width} px ${p.scheme} (${p.name})`).join(', ');
  exceptions.forEach((e, i) => {
    const who = `exception #${i} (${e.rule}, ${e.kind}, at ${e.selector})`;
    const list = (what: string, given: readonly (string | number)[], valid: readonly (string | number)[]): boolean => {
      if (given.length === 0) {
        problems.push(`${who}: ${what} is an empty list, so the entry could never apply (${what === 'states' ? 'states is required: name at least one state' : `leave ${what} out to apply under every one`})`);
        return false;
      }
      const unknown = given.filter((g) => !valid.includes(g));
      for (const g of unknown) problems.push(`${who}: unknown ${what.replace(/s$/, '')} ${JSON.stringify(g)}; valid ${what}: ${valid.map((v) => JSON.stringify(v)).join(', ')}`);
      return unknown.length === 0;
    };
    const okStates = list('states', e.states, known.labels);
    const okWidths = e.widths === undefined || list('widths', e.widths, widths);
    const okSchemes = e.schemes === undefined || list('schemes', e.schemes, schemes);
    if (!okStates || !okWidths || !okSchemes) return;
    const applicable = known.projects.filter((p) => (e.widths === undefined || e.widths.includes(p.width)) && (e.schemes === undefined || e.schemes.includes(p.scheme)));
    if (applicable.length === 0) {
      problems.push(`${who}: no project runs this combination of widths and schemes, so the entry could never apply; the existing (width, scheme) pairs are ${pairs}`);
      return;
    }
    for (const w of e.widths ?? []) if (!applicable.some((p) => p.width === w)) problems.push(`${who}: width ${w} is dead: no project runs it under the schemes the entry names; the existing (width, scheme) pairs are ${pairs}`);
    for (const sc of e.schemes ?? []) if (!applicable.some((p) => p.scheme === sc)) problems.push(`${who}: scheme ${JSON.stringify(sc)} is dead: no project runs it at the widths the entry names; the existing (width, scheme) pairs are ${pairs}`);
  });
  return problems;
}
