import { renderToStaticMarkup } from 'react-dom/server';
import { describe, expect, it } from 'vitest';
import { DocsRoute } from '../src/docs/Layout.tsx';
import { PAGES, pagePath, SECTIONS } from '../src/docs/pages.ts';

const render = (section: string, slug: string): string => renderToStaticMarkup(<DocsRoute pages={PAGES} section={section} slug={slug} />);
const attr = (tag: string, name: string): string | undefined => new RegExp(`\\s${name}="([^"]*)"`).exec(tag)?.[1];
const anchors = (html: string): { href: string; current: string | undefined; text: string }[] =>
  [...html.matchAll(/<a\s[^>]*>[\s\S]*?<\/a>/g)].map((m) => ({ href: (attr(m[0], 'href') ?? '').replaceAll('&amp;', '&'), current: attr(m[0], 'aria-current'), text: m[0].replace(/<[^>]*>/g, '') }));

describe('the docs layout', () => {
  const current = PAGES.find((p) => p.section === 'components' && p.slug === 'overview')!;
  const html = render(current.section, current.slug);

  it('points the skip link at a focusable main', () => {
    const main = /<main\s[^>]*>/.exec(html)?.[0] ?? '';
    expect(anchors(html)[0]).toMatchObject({ href: `#${attr(main, 'id')}`, text: 'Skip to content' });
    expect(attr(main, 'id')).toBe('docs-main');
    expect(attr(main, 'tabindex')).toBe('-1');
    expect(html.match(/<main[\s>]/g)).toHaveLength(1);
  });

  it('has exactly one labelled nav listing every section and its pages', () => {
    expect(html.match(/<nav[\s>]/g)).toHaveLength(1);
    expect(/<nav\s[^>]*>/.exec(html)?.[0].includes('aria-label="Documentation"')).toBe(true);
    expect([...html.matchAll(/<p class="docs-nav-title">([^<]*)<\/p>/g)].map((m) => m[1])).toEqual(SECTIONS.map((s) => s.title));
    expect(html).not.toMatch(/<h2[\s>]|<section[\s>]/);
    expect(html.match(/<h1[\s>]/g)).toHaveLength(1);
    expect(anchors(html).map((a) => a.href)).toEqual(['#docs-main', ...PAGES.map(pagePath), '/']);
  });

  it('marks the current page, and only it, with aria-current=page', () => {
    expect(anchors(html).filter((a) => a.current !== undefined)).toEqual([{ href: pagePath(current), current: 'page', text: current.title }]);
  });

  it('renders a not-found state inside the layout, with the nav and a way back', () => {
    const out = render('nope', 'missing');
    expect(out.match(/<h1[\s>][^]*?<\/h1>/g)).toEqual(['<h1>Not a page</h1>']);
    expect(out.match(/<p role="alert">([^<]*)<\/p>/)?.[1]).toBe('No page nope/missing.');
    expect(out.match(/<nav[\s>]/g)).toHaveLength(1);
    expect(anchors(out).map((a) => [a.href, a.current])).toEqual([['#docs-main', undefined], ...PAGES.map((p) => [pagePath(p), undefined]), ['/', undefined], [pagePath(PAGES[0]!), undefined]]);
    expect(anchors(out).at(-1)?.text).toBe('Back to the documentation');
  });
});
