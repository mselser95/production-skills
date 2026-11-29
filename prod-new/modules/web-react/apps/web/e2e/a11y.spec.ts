// provenance: candidate; ttl: 2027-06-30; subject: the accessibility scan is not vacuous: one page built here holds one known problem per rule and each is reported under the rule id the engine gives it, naming its element (no text alternative, no label, low contrast, no accessible name, a duplicate id used by a label, aria-hidden on a focusable element, a target under 24 px), a clean page is not reported, an undecidable contrast is a finding, the memo reuses a scan only for the same input, and the policy table matches by rule, state, selector and count, fails a stale exception and applies none to a state it does not name
import { expect, test } from '@playwright/test';
import { evaluate, EXCEPTIONS, selectorOf, WCAG_TAGS } from './support/a11y-policy.ts';
import type { Exception, RawResults } from './support/a11y-policy.ts';
import { findAccessibility, scanCount } from './support/a11y.ts';

const html = (body: string) => `<!doctype html><html lang="en"><head><meta charset="utf-8"><title>t</title></head><body style="margin:0"><main><h1>Title</h1>${body}</main></body></html>`;
const scan = (p: import('@playwright/test').Page, body: string) => p.setContent(html(body)).then(() => findAccessibility(p, 'case', { state: undefined, judgeStale: false, exceptions: [], maxListed: 50 }));

const GIF = 'data:image/gif;base64,R0lGODlhAQABAAAAACw=';
// One element per rule, each with its own id and nothing else wrong with it, all in ONE page (one engine run costs about half a second):
// the finding for a rule must name THAT element, so a rule firing on another element does not count. `rule` is what the engine reports.
// `at` is where the engine's selector is expected to point: the element's id, except for a duplicated id, which the engine can only point at by position.
const CASES: ReadonlyArray<{ readonly name: string; readonly rule: string; readonly id: string; readonly at?: string; readonly body: string }> = [
  { name: 'an image with no text alternative', rule: 'image-alt', id: 'c-image', body: `<img id="c-image" src="${GIF}" width="40" height="40">` },
  { name: 'a form field with no label', rule: 'label', id: 'c-field', body: '<input id="c-field" type="text" name="q" style="min-width:44px;min-height:44px">' },
  { name: 'text with too little contrast', rule: 'color-contrast', id: 'c-pale', body: '<p id="c-pale" style="color:#aaa;background:#fff">Pale grey on white</p>' },
  { name: 'a button with no accessible name', rule: 'button-name', id: 'c-noname', body: '<button id="c-noname" type="button" style="min-width:44px;min-height:44px"></button>' },
  { name: 'a duplicate id used by a label', rule: 'duplicate-id-aria', id: 'dup', at: 'input:nth-child', body: '<label for="dup">Name</label><input id="dup" type="text" style="min-width:44px;min-height:44px"><input id="dup" type="text" aria-label="Other" style="min-width:44px;min-height:44px">' },
  { name: 'aria-hidden on a focusable element', rule: 'aria-hidden-focus', id: 'c-hidden', body: '<div id="c-hidden" aria-hidden="true"><button type="button" style="min-width:44px;min-height:44px">Hidden but focusable</button></div>' },
  { name: 'a target smaller than the 2.2 AA minimum (24 by 24 px)', rule: 'target-size', id: 'c-tiny', body: '<button id="c-tiny" type="button" aria-label="a" style="width:10px;height:10px;padding:0;border:0;display:block"></button><button id="c-tiny2" type="button" aria-label="b" style="width:10px;height:10px;padding:0;border:0;display:block;margin-top:2px"></button>' },
];

test.describe('accessibility scan self-test', () => {
  test('the tag set is the five WCAG levels of the policy, pinned', { tag: '@support' }, () => {
    expect([...WCAG_TAGS]).toEqual(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa', 'wcag22aa']);
  });

  test('each known problem is reported under its rule id, naming its element, with the impact and a bounded snippet', { tag: '@support' }, async ({ page }) => {
    const long = 'x'.repeat(400);
    const problems = await scan(page, CASES.map((c) => c.body).join('') + `<img data-pad="${long}" src="${GIF}" width="40" height="40">`);
    const lines = problems.join('\n');
    for (const c of CASES) {
      expect.soft(lines, `${c.name}: ${c.rule} on #${c.id}`).toMatch(new RegExp(`${c.rule} \\((?:critical|serious|moderate|minor|no impact), (?:violation|incomplete)\\) at [^\\n]*${c.at ?? `#${c.id}\\b`}`));
    }
    expect(lines).toContain('...'); // the 400-character attribute is cut
    expect(Math.max(...problems.map((l) => l.length))).toBeLessThan(260);
  });

  test('a clean page has no finding', { tag: '@support' }, async ({ page }) => {
    const body = `<img src="${GIF}" alt="a pixel" width="40" height="40"><label for="q">Search</label><input id="q" type="text" style="min-width:44px;min-height:44px"><p style="color:#222;background:#fff">Dark grey on white</p><button type="button" style="min-width:44px;min-height:44px">Go</button>`;
    expect(await scan(page, body)).toEqual([]);
  });

  test('a contrast the engine cannot decide (text over an image) is a finding, not a pass', { tag: '@support' }, async ({ page }) => {
    const body = `<p style="color:#888;background-image:url(${GIF});padding:20px">Text over a background image</p>`;
    const problems = (await scan(page, body)).join('\n');
    expect(problems).toContain('color-contrast (');
    expect(problems).toContain('incomplete');
  });

  test('a problem inside a frame is reported too, and the frame is named in the selector', { tag: '@support' }, async ({ page }) => {
    const inner = `<!doctype html><html lang="en"><head><title>f</title></head><body><main><img id="in-frame" src="${GIF}" width="40" height="40"></main></body></html>`;
    const problems = (await scan(page, `<iframe id="f1" title="inner" srcdoc="${inner.replaceAll('"', '&quot;')}" style="width:300px;height:120px"></iframe>`)).join('\n');
    expect(problems).toMatch(/image-alt \((?:critical|serious|moderate|minor), violation\) at [^\n]*#f1 >> #in-frame/);
  });

  test('an empty blank tab is skipped when asked, a blank page with content is not, and without the option nothing is skipped', { tag: '@support' }, async ({ page }) => {
    const opts = { state: undefined, judgeStale: false, exceptions: [], skipBlank: true } as const;
    expect(await findAccessibility(page, 'blank', opts)).toEqual([]);
    expect((await findAccessibility(page, 'blank', { ...opts, skipBlank: false })).join('\n'), 'the empty document has no title and no language').toContain('document-title (');
    await page.setContent('<img src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" width="40" height="40">');
    expect((await findAccessibility(page, 'filled', opts)).join('\n'), 'a page with content is scanned although its address is about:blank').toContain('image-alt (');
  });

  test('the memo reuses a scan only for the same input: a changed page is scanned again', { tag: '@support' }, async ({ page }) => {
    const memo = { state: undefined, judgeStale: false, exceptions: [], memo: true } as const;
    await page.setContent(html('<p>one</p>'));
    const n0 = scanCount();
    expect(await findAccessibility(page, 'm', memo)).toEqual([]);
    expect(scanCount()).toBe(n0 + 1);
    expect(await findAccessibility(page, 'm', memo)).toEqual([]);
    expect(scanCount(), 'the same input is not scanned twice').toBe(n0 + 1);
    await page.evaluate(() => document.body.insertAdjacentHTML('beforeend', '<img src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" width="40" height="40">'));
    expect((await findAccessibility(page, 'm', memo)).join('\n')).toContain('image-alt (');
    expect(scanCount(), 'a changed page is scanned again').toBe(n0 + 2);
    expect((await findAccessibility(page, 'm', { ...memo, memo: false })).join('\n'), 'without the memo it always scans').toContain('image-alt (');
    expect(scanCount()).toBe(n0 + 3);
  });

  // The policy table, with made-up results: nothing here needs a browser's opinion.
  const node = (selector: string) => ({ target: [selector], html: `<p class="x">${selector}</p>` });
  const results = (violations: Array<[string, string[]]>, incomplete: Array<[string, string[]]> = []): RawResults => ({
    violations: violations.map(([id, sels]) => ({ id, impact: 'serious', nodes: sels.map(node) })),
    incomplete: incomplete.map(([id, sels]) => ({ id, impact: null, nodes: sels.map(node) })),
  });
  const ex = (o: Partial<Exception> = {}): Exception => ({ rule: 'color-contrast', kind: 'violation', reason: 'test', states: ['ready'], selector: '.a', nodes: 1, ...o });
  const run = (r: RawResults, exceptions: Exception[], o: { state?: string | undefined; stale?: boolean; width?: number } = {}) =>
    evaluate(r, { label: 'x', state: 'state' in o ? o.state : 'ready', width: o.width ?? 360, judgeStale: o.stale ?? true, exceptions });

  test('policy: no exception means every violation and every incomplete result is a finding', { tag: '@support' }, () => {
    expect(run(results([['color-contrast', ['.a']]], [['color-contrast', ['.b']]]), []).join('\n')).toMatch(/2 finding\(s\)[\s\S]*\(serious, violation\)[\s\S]*\(no impact, incomplete\)/);
    expect(run(results([]), [])).toEqual([]);
  });

  test('policy: an exception matches by rule, kind, state, selector and exact count', { tag: '@support' }, () => {
    const r = results([['color-contrast', ['.a']]]);
    expect(run(r, [ex()])).toEqual([]);
    expect(run(r, [ex({ rule: 'label' })]).join('\n')).toContain('1 finding(s)');
    expect(run(r, [ex({ kind: 'incomplete' })]).join('\n')).toContain('1 finding(s)');
    expect(run(r, [ex({ selector: '.b' })]).join('\n')).toContain('1 finding(s)');
    expect(run(r, [ex({ states: ['other'] })]).join('\n')).toContain('1 finding(s)');
    const other = results([['color-contrast', ['.a', '.b']]]);
    expect(run(other, [ex()]).join('\n')).toContain('1 finding(s)'); // a second element with the same problem is a new finding
    const same = results([['color-contrast', ['.a', '.a']]]);
    expect(run(same, [ex()]).join('\n')).toContain('says 1 element(s) in this state and 2 matched'); // the count is exact
  });

  test('policy: an exception that matches nothing, or a different count, fails as stale in its own state only', { tag: '@support' }, () => {
    const clean = results([]);
    expect(run(clean, [ex()]).join('\n')).toContain('stale exception: color-contrast (violation) at .a says 1 element(s) in this state and 0 matched');
    expect(run(results([['color-contrast', ['.a']]]), [ex({ nodes: 2 })]).join('\n')).toContain('says 2 element(s) in this state and 1 matched');
    expect(run(clean, [ex()], { state: 'other' })).toEqual([]); // a state the exception does not name: not judged
    expect(run(clean, [ex()], { stale: false })).toEqual([]); // a final-state check never judges staleness
    expect(run(clean, [ex()], { state: undefined })).toEqual([]); // a page with no settled label has no exception to judge
  });

  test('policy: an exception limited to widths applies at those widths only', { tag: '@support' }, () => {
    const r = results([['color-contrast', ['.a']]]);
    expect(run(r, [ex({ widths: [360] })], { width: 360 })).toEqual([]);
    expect(run(r, [ex({ widths: [360] })], { width: 1280 }).join('\n')).toContain('1 finding(s)');
  });

  test('policy: no exception applies to a state with no label, and long lists are bounded', { tag: '@support' }, () => {
    const r = results([['color-contrast', ['.a']]]);
    expect(run(r, [ex()], { state: undefined, stale: false }).join('\n')).toContain('1 finding(s)');
    const many = results([['label', Array.from({ length: 30 }, (_, i) => `.n${i}`)]]);
    const out = run(many, []);
    expect(out[0]).toBe('30 finding(s)');
    expect(out.join('\n')).toContain('... and 22 more');
    expect(selectorOf({ target: [['#frame', '.in']], html: '' })).toBe('#frame >> .in');
  });

  test('policy: the shipped table is pinned: every entry carries a reason and the count is written down here', { tag: '@support' }, () => {
    expect(EXCEPTIONS.length).toBe(0);
    for (const e of EXCEPTIONS) {
      expect(e.reason.length, `${e.rule}: a reason`).toBeGreaterThan(20);
      expect(e.states.length, `${e.rule}: at least one state`).toBeGreaterThan(0);
    }
  });
});
