import { describe, expect, it } from 'vitest';
import { findPage, PAGES, pagePath } from '../src/docs/pages.ts';
import { pageUrl, parseRoute, rowId, rowUrl } from '../src/routes.ts';

describe('row addresses', () => {
  it('turns a state text into a slug', () => {
    expect(rowId('default, with every callback a caller can pass')).toBe('default-with-every-callback-a-caller-can-pass');
    expect(rowId('  --No visible label, named by aria-label--  ')).toBe('no-visible-label-named-by-aria-label');
  });

  it('round-trips a row address through the route parser', () => {
    expect(parseRoute(rowUrl('Switch', 'on', 'rtl').slice(1))).toEqual({ kind: 'row', component: 'Switch', id: 'on', dir: 'rtl' });
    expect(parseRoute(rowUrl('Button', 'disabled').slice(1))).toEqual({ kind: 'row', component: 'Button', id: 'disabled', dir: 'ltr' });
  });

  it('lists the index for no parameters and refuses a half address or an unknown direction', () => {
    expect(parseRoute('')).toEqual({ kind: 'index' });
    expect(parseRoute('?c=Switch').kind).toBe('bad');
    expect(parseRoute('?row=on').kind).toBe('bad');
    expect(parseRoute('?c=Switch&row=on&dir=up').kind).toBe('bad');
  });
});

describe('docs routes', () => {
  it('round-trips a page address and refuses a malformed or mixed one', () => {
    expect(parseRoute(pageUrl('components', 'button').slice(1))).toEqual({ kind: 'page', section: 'components', slug: 'button' });
    expect(parseRoute('?page=components').kind).toBe('bad');
    expect(parseRoute('?page=A/b').kind).toBe('bad');
    expect(parseRoute('?page=components/button&c=Switch').kind).toBe('bad');
  });

  it('routes every registered page to itself', () => {
    for (const p of PAGES) {
      const r = parseRoute(pagePath(p).slice(1));
      expect(r.kind).toBe('page');
      if (r.kind === 'page') expect(findPage(r.section, r.slug)).toBe(p);
    }
  });

  it('has one route per page: no two pages share an address', () => {
    const urls = PAGES.map(pagePath);
    expect(new Set(urls).size).toBe(urls.length);
  });

  it('registers every route: each address in the independent list resolves to a registered page', () => {
    // A literal list, not derived from PAGES: later tasks add addresses to it, and removing a page makes this red.
    const ADDRESSES = ['?page=foundations%2Foverview', '?page=components%2Foverview', '?page=patterns%2Foverview'];
    for (const a of ADDRESSES) {
      const r = parseRoute(a);
      expect(r.kind).toBe('page');
      if (r.kind === 'page') expect(findPage(r.section, r.slug)).toBeDefined();
    }
  });

  const BAD = { kind: 'bad', why: 'a docs page address is page=<section>/<slug> and nothing else' };
  it.each([
    ['a duplicate page', '?page=components/button&page=components/button'],
    ['an unknown parameter', '?page=components/button&x=1'],
    ['a dot-dot segment', '?page=..'],
    ['a dot-dot path', '?page=components/..'],
    ['an encoded slash in one part', '?page=components%2F%2Fbutton'],
    ['an encoded double slash', '?page=%2F%2Fevil'],
    ['an empty value', '?page='],
    ['an uppercase slug', '?page=Components/Button'],
  ])('refuses %s', (_name, search) => {
    expect(parseRoute(search)).toEqual(BAD);
  });
});
