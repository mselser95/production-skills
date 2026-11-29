// provenance: candidate; ttl: 2027-06-30; subject: assertNoOverflow is not vacuous: a clean static page passes it, a standard visually-hidden label passes it (the same 1 px box without a clip does not), and a page with a 2000 px element, a clipped child or an unmarked scroller fails it, while a marked scroller passes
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

  const HIDDEN = 'position:absolute;width:1px;height:1px;margin:-1px;padding:0;overflow:hidden;white-space:nowrap;border:0';
  test('a standard visually-hidden label is not reported, the same box without the clip is', { tag: '@support' }, async ({ page: p }) => {
    const label = 'an accessible only label that is much wider than one pixel';
    await p.setContent(page(`<main><button>Save<span style="${HIDDEN};clip:rect(0 0 0 0)">${label}</span></button></main>`));
    await assertNoOverflow(p);
    await p.setContent(page(`<main><button>Save<span style="${HIDDEN};clip-path:inset(50%)">${label}</span></button></main>`));
    await assertNoOverflow(p);
    await p.setContent(page(`<main><button>Save<span style="${HIDDEN}">${label}</span></button></main>`));
    await expect(assertNoOverflow(p)).rejects.toThrow(/clip/);
  });
});
