import { patternFault } from './judge.ts';
import { CHECKS } from './known-failures.ts';
import type { KnownFailure } from './known-failures.ts';

/**
 * What must hold of the known-failure list as a VALUE, whatever the source text looks like (an entry written as a call or a spread counts like any other):
 * its length equals the pin, and every entry has a `check` of CHECKS, a non-empty `reason`, and a non-empty `match` array of patterns that `patternFault` accepts
 * (the same rule the judge applies lazily to the entries of one row). Returns the findings, one line each; none: the list is as pinned.
 * The browser tier's config calls it when it loads and refuses to start on any finding.
 */
export function validateKnownFailures(list: readonly KnownFailure[], pinned: number): string[] {
  const out: string[] = [];
  if (!Number.isInteger(pinned) || pinned < 0) out.push(`the known-failure pin is ${String(pinned)}, not a non-negative integer`);
  else if (list.length !== pinned) out.push(`the known-failure list has ${list.length} entries and the pin says ${pinned}: growing the list is a deliberate edit of both`);
  list.forEach((k: Partial<KnownFailure> | null | undefined, i) => {
    const at = `known-failure entry ${i}`;
    if (k === null || typeof k !== 'object') { out.push(`${at} is not an object`); return; }
    if (!(CHECKS as readonly unknown[]).includes(k.check)) out.push(`${at}: check ${JSON.stringify(k.check)} is not one of ${CHECKS.join(', ')}`);
    if (typeof k.reason !== 'string' || k.reason.trim() === '') out.push(`${at}: reason is empty (say what was measured and why it is accepted today)`);
    if (!Array.isArray(k.match) || k.match.length === 0) out.push(`${at}: match is not a non-empty array (an entry with no patterns would excuse nothing, or the whole row)`);
    else {
      for (const rx of k.match as unknown[]) {
        if (!(rx instanceof RegExp)) out.push(`${at}: match holds ${String(rx)}, which is not a RegExp`);
        else {
          const fault = patternFault(rx);
          if (fault !== null) out.push(`${at}: pattern ${fault}`);
        }
      }
    }
  });
  return out;
}
