import { KNOWN_FAILURES } from './known-failures.ts';
import type { Check, KnownFailure } from './known-failures.ts';

/**
 * The verdict of one check on one row. `problems` is what the measurement found (empty: it passed).
 * - no entry in the known-failure list: any problem throws, naming the check and the row;
 * - an entry: the measurement MUST still fail (a pass throws "stale": delete the entry), and the entry is returned so the test can annotate itself.
 */
export function judge(check: Check, component: string, row: string, problems: readonly string[], list: readonly KnownFailure[] = KNOWN_FAILURES): KnownFailure | undefined {
  const known = list.find((k) => k.check === check && k.component === component && k.row === row);
  if (known !== undefined) {
    if (problems.length === 0) throw new Error(`stale known failure: ${check} ${component}/${row} now passes: delete its entry from e2e/support/known-failures.ts (reason was: ${known.reason})`);
    return known;
  }
  if (problems.length > 0) throw new Error(`${check} ${component}/${row}:\n  ${problems.join('\n  ')}`);
  return undefined;
}
