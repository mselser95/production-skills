import { KNOWN_FAILURES } from './known-failures.ts';
import type { Check, KnownFailure } from './known-failures.ts';

/**
 * The verdict of one check on one row. `problems` is what the measurement found (empty: it passed); `project` is the project the test runs in.
 * The entries that APPLY are those of this (check, component, row) whose `projects` (when present) names the project. Then:
 * - every problem must match a pattern of some applicable entry; otherwise the test throws naming the unmatched problems (with no applicable entry at all, that is every problem);
 * - an applicable entry none of whose patterns matched a problem is STALE (the component was fixed, or the measurement changed): the test throws, delete or correct the entry;
 * - the applicable entries are returned so the test can annotate itself.
 * A filtered run (`-g`, one project) that does not run the entry's test does not judge it: staleness is judged only where the test runs.
 */
export function judge(check: Check, component: string, row: string, problems: readonly string[], list: readonly KnownFailure[] = KNOWN_FAILURES, project?: string): KnownFailure[] {
  const applicable = list.filter((k) => k.check === check && k.component === component && k.row === row && (k.projects === undefined || (project !== undefined && k.projects.includes(project))));
  const excused = (k: KnownFailure, p: string): boolean => k.match.some((rx) => rx.test(p));
  const unmatched = problems.filter((p) => !applicable.some((k) => excused(k, p)));
  if (unmatched.length > 0) {
    const note = applicable.length > 0 ? ` (${applicable.length} known failure entr${applicable.length === 1 ? 'y' : 'ies'} for this row excuse only the problems they match; the rest is new)` : '';
    throw new Error(`${check} ${component}/${row}${note}:\n  ${unmatched.join('\n  ')}`);
  }
  for (const k of applicable) {
    if (!problems.some((p) => excused(k, p))) {
      throw new Error(`stale known failure: ${check} ${component}/${row} matched no problem (${problems.length === 0 ? 'it now passes' : `it reports: ${problems.join(' | ')}`}): delete or correct its entry in e2e/support/known-failures.ts (reason was: ${k.reason})`);
    }
  }
  return applicable;
}
