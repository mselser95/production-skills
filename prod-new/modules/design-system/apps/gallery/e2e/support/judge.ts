import { KNOWN_FAILURES } from './known-failures.ts';
import type { Check, KnownFailure } from './known-failures.ts';

/**
 * The verdict of one check on one row. `problems` is what the measurement found (empty: it passed); `project` is the project the test runs in.
 * The entries that APPLY are those of this (check, component, row) whose `projects` (when present) names the project. Then:
 * - every problem must match a pattern of some applicable entry; otherwise the test throws naming the unmatched problems (with no applicable entry at all, that is every problem);
 * - a PATTERN of an applicable entry that matched no problem is STALE (the component was fixed, wholly or in part, or the measurement changed): the test throws naming the pattern, delete or correct it;
 * - a pattern must be anchored to the start of the problem text (`^`), carry at least MIN_LITERAL literal characters, and have no `g` or `y` flag (see `patternFault`): a pattern that could excuse any problem is refused;
 * - the applicable entries are returned so the test can annotate itself.
 * A filtered run (`-g`, one project) that does not run the entry's test does not judge it: staleness is judged only where the test runs.
 */
/** The fewest literal characters a pattern must carry: the shipped patterns have 30 or more, and `^.*`, `^\w+` and `^.` have none. */
export const MIN_LITERAL = 16;

/** Why a pattern may not be used to excuse a problem, or null when it may. */
export function patternFault(rx: RegExp): string | null {
  if (rx.global || rx.sticky) return `${rx} has the ${rx.global ? 'g' : 'y'} flag (a stateful pattern gives a different answer on a second test)`;
  if (!rx.source.startsWith('^')) return `${rx} is not anchored to the start of the problem text (begin it with ^)`;
  // Literal characters: what is left after the class escapes (\d \w \s \b ...) and the metacharacters are taken out; an escaped punctuation mark (\.) counts as none.
  const literal = rx.source.replace(/\\[dDwWsSbBnrtfv]/g, '').replace(/\\(.)/g, '$1').replace(/[\^$.*+?()[\]{}|]/g, '').length;
  if (literal < MIN_LITERAL) return `${rx} carries ${literal} literal characters, fewer than ${MIN_LITERAL}: it would excuse too much`;
  return null;
}

export function judge(check: Check, component: string, row: string, problems: readonly string[], list: readonly KnownFailure[] = KNOWN_FAILURES, project?: string): KnownFailure[] {
  const applicable = list.filter((k) => k.check === check && k.component === component && k.row === row && (k.projects === undefined || (project !== undefined && k.projects.includes(project))));
  for (const k of applicable) for (const rx of k.match) {
    const fault = patternFault(rx);
    if (fault !== null) throw new Error(`known failure ${check} ${component}/${row}: pattern ${fault}`);
  }
  const excused = (k: KnownFailure, p: string): boolean => k.match.some((rx) => rx.test(p));
  const unmatched = problems.filter((p) => !applicable.some((k) => excused(k, p)));
  if (unmatched.length > 0) {
    const note = applicable.length > 0 ? ` (${applicable.length} known failure entr${applicable.length === 1 ? 'y' : 'ies'} for this row excuse only the problems they match; the rest is new)` : '';
    throw new Error(`${check} ${component}/${row}${note}:\n  ${unmatched.join('\n  ')}`);
  }
  for (const k of applicable) {
    for (const rx of k.match) {
      if (!problems.some((p) => rx.test(p))) {
        throw new Error(`stale known failure: ${check} ${component}/${row}: the pattern ${rx} matched no problem (${problems.length === 0 ? 'the row now passes' : `the row reports: ${problems.join(' | ')}`}): delete or correct it in e2e/support/known-failures.ts (reason was: ${k.reason})`);
      }
    }
  }
  return applicable;
}
