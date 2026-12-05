import { describe, expect, it } from 'vitest';
import { COMPONENT_DOCS_PAGES } from '../src/docs/components/index.ts';
import { FOUNDATIONS_PAGES } from '../src/docs/foundations/index.ts';
import { PATTERN_PAGES } from '../src/docs/patterns/index.ts';
import { findPage, PAGES, pagePath, SECTIONS } from '../src/docs/pages.ts';
import { pageUrl } from '../src/routes.ts';
import { diffPages } from '../e2e/support/manifest.ts';

// Pages that must stay registered. Later tasks add pages to PAGES freely; removing one of these is a decision this test makes visible.
const SEEDED = ['foundations/overview', 'components/overview', 'patterns/overview'];

describe('the docs page registry', () => {
  it('keeps the seeded pages registered', () => {
    const have = PAGES.map((p) => `${p.section}/${p.slug}`);
    for (const s of SEEDED) expect(have).toContain(s);
  });

  it("is exactly each section's overview followed by its list, in the section order", () => {
    const overview = (section: string) => PAGES.find((p) => p.section === section && p.slug === 'overview')!;
    expect(PAGES).toEqual([overview('foundations'), ...FOUNDATIONS_PAGES, overview('components'), ...COMPONENT_DOCS_PAGES, overview('patterns'), ...PATTERN_PAGES]);
    expect(PAGES.filter((p) => p.slug === 'overview').map((p) => `${p.section}/${p.slug}`)).toEqual(SEEDED);
  });

  it('puts every page in a known section, and every section has a page', () => {
    const ids = SECTIONS.map((s) => s.id);
    for (const p of PAGES) expect(ids).toContain(p.section);
    for (const id of ids) expect(PAGES.some((p) => p.section === id)).toBe(true);
  });

  it('gives every page a title and a body', () => {
    for (const p of PAGES) {
      expect(p.title.length).toBeGreaterThan(0);
      expect(p.render()).toBeTruthy();
    }
  });

  it('builds the address with the one grammar', () => {
    expect(pagePath(PAGES[0]!)).toBe(pageUrl(PAGES[0]!.section, PAGES[0]!.slug));
    expect(findPage('nope', 'overview')).toBeUndefined();
  });
});

describe('the manifest check compares lists, not sets', () => {
  const a = { section: 'patterns', slug: 'form', title: 'Form' };
  const b = { section: 'patterns', slug: 'data-list', title: 'DataList' };
  it('is in step when both lists hold the same pages once', () => expect(diffPages([a, b], [b, a])).toEqual([]));
  it('names a page that is missing and a page that has no entry', () => expect(diffPages([a], [b])).toEqual(['registered page patterns/data-list is missing from the manifest', 'manifest entry patterns/form has no page']));
  it('fails a page registered twice', () => expect(diffPages([a, a, b], [a, b])).toEqual(['manifest entry patterns/form is registered 2 times']));
  it('fails a page that is in the page lists twice', () => expect(diffPages([a], [a, a])).toEqual(['page patterns/form is in the page lists 2 times']));
});

