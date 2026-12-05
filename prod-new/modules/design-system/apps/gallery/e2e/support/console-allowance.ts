/**
 * The console errors a test may see: each expected text lets through EXACTLY ONE matching message. Returns the problems (empty = fine): an expected message that did not happen,
 * a second (or more) message matching the same text, and every message nothing expects. Pure, so the rule is unit-tested (test/console-allowance.test.ts).
 */
export function consoleProblems(seen: readonly string[], expected: readonly string[]): string[] {
  const rest = [...seen];
  const problems: string[] = [];
  for (const text of expected) {
    const hits = text === '' ? [] : rest.filter((m) => m.includes(text));
    if (hits.length !== 1) problems.push(`expected exactly one console error containing ${JSON.stringify(text)}, saw ${hits.length}`);
    const first = hits[0];
    if (first !== undefined) rest.splice(rest.indexOf(first), 1);
  }
  return [...problems, ...rest];
}
