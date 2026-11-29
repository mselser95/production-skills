import AxeBuilder from '@axe-core/playwright';
import type { Page } from '@playwright/test';
import { EXCEPTIONS, evaluate, WCAG_TAGS } from './a11y-policy.ts';
import type { Context, Exception, RawResults } from './a11y-policy.ts';

// The accessibility scan, run by the shared fixture on every checked state (`settled`) and on the final state of every open page
// (teardown). THE ONLY FILE THAT IMPORTS THE SCAN LIBRARY: preflight.ts refuses a spec that does. It builds the scan with ONE call of
// the builder's `options`: run only the tag set of a11y-policy.ts, and keep the `violations` and `incomplete` results (the other result
// types are not needed and cost a third of a run to serialise). There is no include / exclude / disable call anywhere: exceptions live
// in the policy table, applied after the scan. Automated scanning finds only part of the problems (see the README): a floor, not a verdict.

let scans = 0;
/** How many times the engine really ran in this process (a memo hit does not count): the self-test reads it. */
export const scanCount = (): number => scans;

export async function scan(page: Page): Promise<RawResults> {
  await page.evaluate(() => document.fonts.ready.then(() => undefined));
  scans += 1;
  const builder = new AxeBuilder({ page }).options({ runOnly: { type: 'tag', values: [...WCAG_TAGS] }, resultTypes: ['violations', 'incomplete'] });
  // The library's default mode opens an extra blank page in the context for EVERY scan to merge per-frame partial results (about a third of
  // a second each). A page with no child frame has nothing to merge, so it uses the library's single-document mode; a page that has frames
  // keeps the default mode, which also reaches cross-origin frames. The tag set and the rules are the same in both.
  if (page.frames().length === 1) builder.setLegacyMode(true);
  const r = await builder.analyze();
  return r as unknown as RawResults;
}

// Cost: one engine run is about half a second, and the tier asks for ~20 per viewport. With `memo`, a state whose input is the same as one
// already scanned in THIS worker process (same viewport width, same focused element, same document HTML) reuses that scan's raw results;
// the policy is still evaluated on them, so a stale exception is judged as before. What the key cannot see: a change that leaves the HTML
// as it was (a rule inserted through the style sheet object model, a :hover state). The shared fixture asks for the memo; the self-test
// does not, so its pages are always really scanned.
const memo = new Map<string, RawResults>();
const keyOf = (page: Page): Promise<string> =>
  page.evaluate(() => {
    const a = document.activeElement;
    const rules = Array.from(document.styleSheets).reduce((n, s) => n + (() => { try { return s.cssRules.length; } catch { return 0; } })(), 0);
    return `${window.innerWidth}|${a === null ? '' : `${a.tagName}#${a.id}.${String(a.className)}`}|${rules}|${document.documentElement.outerHTML}`;
  });

export interface A11yOptions {
  /** The settled label exceptions are matched against; undefined: none apply. */
  readonly state: string | undefined;
  readonly judgeStale: boolean;
  readonly exceptions?: readonly Exception[];
  /** Reuse the scan of an identical input seen earlier in this process (see above). */
  readonly memo?: boolean;
  /** Findings listed in full (default 8: the message stays short). */
  readonly maxListed?: number;
  /** Leave out a page that is still the blank page of a new tab (about:blank, nothing in its body): there is nothing of the app to scan. */
  readonly skipBlank?: boolean;
}

const isBlank = (page: Page): Promise<boolean> =>
  page.evaluate(() => location.href === 'about:blank' && document.body !== null && document.body.childElementCount === 0 && (document.body.textContent ?? '').trim() === '');

/** The problems of the page's current state (empty: none), under the shipped exceptions unless a table is passed (the self-test does). */
export async function findAccessibility(page: Page, label: string, o: A11yOptions): Promise<string[]> {
  const ctx: Context = { label, state: o.state, width: page.viewportSize()?.width ?? 0, judgeStale: o.judgeStale, exceptions: o.exceptions ?? EXCEPTIONS, ...(o.maxListed === undefined ? {} : { maxListed: o.maxListed }) };
  if (o.skipBlank === true && (await isBlank(page))) return [];
  let raw: RawResults | undefined;
  let key = '';
  if (o.memo === true) {
    key = await keyOf(page);
    raw = memo.get(key);
  }
  if (raw === undefined) {
    raw = await scan(page);
    if (o.memo === true) memo.set(key, raw);
  }
  return evaluate(raw, ctx);
}

export async function assertAccessible(page: Page, label: string, o: A11yOptions): Promise<void> {
  const problems = await findAccessibility(page, label, o);
  if (problems.length > 0) throw new Error(`accessibility: ${problems.join('\n')}`);
}
