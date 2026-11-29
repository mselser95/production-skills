// provenance: candidate; ttl: 2027-06-30; subject: assertNoOverflow is not vacuous: a clean static page passes it, and a page with a 2000 px element, a clipped child or an unmarked scroller fails it, while a marked scroller passes
import { expect, test } from '@playwright/test';
import { assertNoOverflow, findOverflow } from './support/overflow.ts';

const page = (body: string) => `<!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1"></head><body style="margin:0">${body}</body></html>`;

test.describe('assertNoOverflow self-test', () => {
  test('a clean page passes', { tag: '@support' }, async ({ page: p }) => {
    await p.setContent(page('<main><h1>Title</h1><p>Short text that wraps inside its box.</p></main>'));
    await assertNoOverflow(p);
  });

  test('a 2000 px element fails, as a page overflow and as a box outside the viewport', { tag: '@support' }, async ({ page: p }) => {
    await p.setContent(page('<main><div id="wide" style="width:2000px;height:10px">wide</div></main>'));
    await expect(assertNoOverflow(p)).rejects.toThrow(/overflow: \d+ finding/);
    const kinds = (await findOverflow(p)).map((f) => f.kind);
    expect(kinds).toContain('page');
    expect(kinds).toContain('box');
  });

  test('a child wider than its clipping parent fails as clip', { tag: '@support' }, async ({ page: p }) => {
    await p.setContent(page('<div style="width:100px;overflow:hidden"><span style="display:inline-block;width:300px">clipped</span></div>'));
    await expect(assertNoOverflow(p)).rejects.toThrow(/clip/);
  });

  test('an unmarked scroller fails and a data-scrollable one passes', { tag: '@support' }, async ({ page: p }) => {
    const inner = '<div style="width:600px;height:10px">x</div>';
    await p.setContent(page(`<div style="width:100px;overflow:auto">${inner}</div>`));
    await expect(assertNoOverflow(p)).rejects.toThrow(/clip/);
    await p.setContent(page(`<div data-scrollable style="width:100px;overflow:auto">${inner}</div>`));
    await assertNoOverflow(p);
  });
});
