import type { Page } from '@playwright/test';

// assertNoOverflow(page): the layout check run after every state of every flow (see fixtures.ts, `settled`).
// Three tests, all in the page itself, all with a 1 px tolerance for sub-pixel rounding:
//   page   the document scrolls sideways (documentElement.scrollWidth > clientWidth)
//   box    a rendered element's box leaves the viewport (left < 0 or right > innerWidth)
//   clip   an element holds content wider than itself (scrollWidth > clientWidth), which is clipped or an accidental scroller
// An intentional scroller carries `data-scrollable`: it and its descendants are exempt from `box` and `clip`.
// The standard visually-hidden label (the idiom the design system's CSS grammar allows for an accessible-only label) is skipped, with
// its descendants: computed position absolute, a box of at most 1 px by 1 px, overflow hidden, and `clip` or `clip-path` set. The same
// box without the clip (a real 1 px box hiding text by mistake) is still reported.
// Fonts are awaited first: a late font changes widths.

export interface Finding {
  readonly kind: 'page' | 'box' | 'clip';
  readonly where: string;
  readonly detail: string;
}

export async function findOverflow(page: Page): Promise<Finding[]> {
  await page.evaluate(() => document.fonts.ready.then(() => undefined));
  return page.evaluate((): Finding[] => {
    const TOLERANCE = 1;
    const found: Finding[] = [];
    const vw = window.innerWidth;
    const describe = (el: Element): string => {
      const id = el.id === '' ? '' : `#${el.id}`;
      const cls = typeof el.className === 'string' && el.className !== '' ? `.${el.className.trim().split(/\s+/).join('.')}` : '';
      return `${el.tagName.toLowerCase()}${id}${cls}`;
    };
    const root = document.documentElement;
    if (root.scrollWidth > root.clientWidth + TOLERANCE) {
      found.push({ kind: 'page', where: 'html', detail: `scrollWidth ${root.scrollWidth} > clientWidth ${root.clientWidth} (viewport ${vw})` });
    }
    const visuallyHidden = (el: Element): boolean => {
      const st = getComputedStyle(el);
      const r = el.getBoundingClientRect();
      const clipped = (st.clip !== 'auto' && st.clip !== '') || (st.clipPath !== 'none' && st.clipPath !== '');
      return st.position === 'absolute' && r.width <= 1 && r.height <= 1 && st.overflowX === 'hidden' && st.overflowY === 'hidden' && clipped;
    };
    const inHiddenLabel = (el: Element): boolean => {
      for (let p: Element | null = el; p !== null && p !== document.body; p = p.parentElement) if (visuallyHidden(p)) return true;
      return false;
    };
    for (const el of Array.from(document.body.querySelectorAll('*'))) {
      if (el.closest('[data-scrollable]') !== null) continue;
      if (inHiddenLabel(el)) continue;
      const style = getComputedStyle(el);
      if (style.display === 'none' || style.display === 'contents' || style.visibility === 'hidden') continue;
      const rect = el.getBoundingClientRect();
      if (rect.width === 0 && rect.height === 0) continue;
      if (rect.left < -TOLERANCE || rect.right > vw + TOLERANCE) {
        found.push({ kind: 'box', where: describe(el), detail: `left ${rect.left.toFixed(1)}, right ${rect.right.toFixed(1)}, viewport ${vw}` });
      }
      if (style.display !== 'inline' && el.scrollWidth > el.clientWidth + TOLERANCE) {
        found.push({ kind: 'clip', where: describe(el), detail: `scrollWidth ${el.scrollWidth} > clientWidth ${el.clientWidth}` });
      }
    }
    return found;
  });
}

export async function assertNoOverflow(page: Page): Promise<void> {
  const found = await findOverflow(page);
  if (found.length > 0) {
    const lines = found.slice(0, 8).map((f) => `  ${f.kind}: ${f.where}: ${f.detail}`);
    throw new Error(`overflow: ${found.length} finding(s)\n${lines.join('\n')}`);
  }
}
