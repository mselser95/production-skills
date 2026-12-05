// provenance: candidate; ttl: 2027-06-30; subject: the foundations pages render every token of the tokens package, generated from it and not copied
import { built, cssValue, cssVarName, declarations, MODES, rawJson } from '@ds-scope/tokens';
import { renderToStaticMarkup } from 'react-dom/server';
import { describe, expect, it } from 'vitest';
import { DocsRoute } from '../src/docs/Layout.tsx';
import { FOUNDATIONS_PAGES } from '../src/docs/foundations/index.ts';
import { PAGES } from '../src/docs/pages.ts';

const html = (slug: string): string => {
  const page = FOUNDATIONS_PAGES.find((p) => p.slug === slug);
  if (page === undefined) throw new Error(`no foundations page ${slug}`);
  return renderToStaticMarkup(page.render());
};
const decode = (s: string): string => s.replaceAll('&quot;', '"').replaceAll('&amp;', '&').replaceAll('&#x27;', "'").replaceAll('&lt;', '<').replaceAll('&gt;', '>');
const rowHeads = (h: string): string[] => [...h.matchAll(/<th scope="row">([^<]*)<\/th>/g)].map((m) => decode(m[1] ?? ''));
const attrAll = (h: string, name: string): string[] => [...h.matchAll(new RegExp(`\\sdata-${name}="([^"]*)"`, 'g'))].map((m) => decode(m[1] ?? ''));

// An independent walk of the raw DTCG JSON: a leaf is an object with `$value`; keys that start with `$` are metadata.
const walk = (n: unknown, path: string[] = []): string[] => {
  if (typeof n !== 'object' || n === null) return [];
  if ('$value' in n) return [path.join('.')];
  return Object.entries(n).filter(([k]) => !k.startsWith('$')).flatMap(([k, v]) => walk(v, [...path, k]));
};
const sharedPaths = [...walk(rawJson.primitives), ...walk(rawJson.dimensions), ...walk(rawJson.typography)];
const themePaths = { light: walk(rawJson.semantic.light), dark: walk(rawJson.semantic.dark) };

describe('the foundations pages', () => {
  it('export exactly Color, Type, Spacing and Tokens, in the foundations section, with unique addresses', () => {
    expect(FOUNDATIONS_PAGES.map((p) => [p.section, p.slug, p.title])).toEqual([
      ['foundations', 'color', 'Color'],
      ['foundations', 'type', 'Type'],
      ['foundations', 'spacing', 'Spacing'],
      ['foundations', 'tokens', 'Tokens'],
    ]);
    const addresses = PAGES.map((p) => `${p.section}/${p.slug}`);
    expect(new Set(addresses).size).toBe(addresses.length);
    for (const p of FOUNDATIONS_PAGES) expect(PAGES.filter((q) => q === p)).toEqual([p]);
  });

  it('give every page one h1 named like its title', () => {
    // The layout owns the h1 (its title is the page's); a page body that wrote its own would make two on the page.
    for (const p of FOUNDATIONS_PAGES) {
      expect(html(p.slug)).not.toMatch(/<h1[\s>]/);
      expect(renderToStaticMarkup(<DocsRoute pages={FOUNDATIONS_PAGES} section="foundations" slug={p.slug} />).match(/<h1>[^<]*<\/h1>/g)).toEqual([`<h1>${p.title}</h1>`]);
    }
  });

  it('the Tokens page lists every token of the sources, once per table, in order, with its CSS declarations', () => {
    const h = html('tokens');
    expect(rowHeads(h)).toEqual([...sharedPaths, ...themePaths.light, ...themePaths.dark]);
    const decls = [...h.matchAll(/<code>([^<]*)<\/code>/g)].map((m) => decode(m[1] ?? ''));
    const expected = [...Object.values(built.shared), ...Object.values(built.themes.light), ...Object.values(built.themes.dark)].flatMap((t) => declarations(t).map(([n, v]) => `${n}: ${v}`));
    expect(decls).toEqual(expected);
  });

  it('the Color page shows a swatch, variable and value for every colour token, per table', () => {
    const h = html('color');
    const colourShared = Object.values(built.shared).filter((t) => t.type === 'color').map((t) => t.path);
    expect(attrAll(h, 'swatch')).toEqual([...colourShared, ...themePaths.light, ...themePaths.dark]);
    expect(rowHeads(h)).toEqual([...colourShared, ...themePaths.light, ...themePaths.dark]);
    for (const m of MODES) {
      for (const t of Object.values(built.themes[m])) {
        expect(h).toContain(`<td><code>${cssVarName(t.path)}</code></td><td><code>${cssValue(t)}</code></td>`);
        expect(h).toContain(`background:${cssValue(t)}`);
      }
    }
  });

  it('the Type page sets one sample per typography token with its own declarations', () => {
    const h = html('type');
    const typo = walk(rawJson.typography);
    expect(rowHeads(h)).toEqual(typo);
    expect(attrAll(h, 'sample')).toEqual(typo);
    for (const t of Object.values(built.shared).filter((x) => x.layer === 'typography')) {
      const v = t.value as Record<string, string>;
      expect(h).toContain(`<code>${cssVarName(t.path)}-font-size: ${v['fontSize']}</code>`.replaceAll('"', '&quot;'));
    }
  });

  it('the Spacing page draws a bar as long as each spacing token', () => {
    const h = html('spacing');
    const space = sharedPaths.filter((p) => /^(spacing|space)\./.test(p));
    expect(space.length).toBeGreaterThan(20);
    expect(rowHeads(h)).toEqual(space);
    expect(attrAll(h, 'bar')).toEqual(space);
    for (const p of space) {
      const t = built.shared[p];
      expect(t, p).toBeDefined();
      expect(h).toContain(`<code>${cssValue(t!)}</code>`);
      expect(h).toContain(`inline-size:${cssValue(t!)}`);
    }
  });
});
