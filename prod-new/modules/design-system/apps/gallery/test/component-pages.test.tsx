import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { renderToStaticMarkup } from 'react-dom/server';
import { createElement, Fragment } from 'react';
import { prerender } from 'react-dom/static';
import * as ui from '@ds-scope/ui';
import { describe, expect, it } from 'vitest';
import { discover } from '../src/discover.ts';
import { ComponentIndex } from '../src/docs/components/ComponentIndex.tsx';
import { buildComponentPages, componentOfFile, componentsOf, parseReadmeSection } from '../src/docs/components/ComponentPage.tsx';
import { SectionBoundary } from '../src/docs/components/SectionBoundary.tsx';
import { COMPONENT_DOCS_PAGES, COMPONENT_INDEX_PAGE, COMPONENT_PAGES, lazyComponentPages, loadComponentPage } from '../src/docs/components/index.ts';
import { pagePath } from '../src/docs/pages.ts';

const UI = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..', 'packages', 'ui');
const README = readFileSync(join(UI, 'README.md'), 'utf8');
const rows = discover();
const built = buildComponentPages(rows, README);

// The ui package's public components: its PascalCase value exports. `Radio` is the one export with no page of its own: it is a part of `RadioGroup` (its rows sit in RadioGroup.rows.tsx, its README section is `## RadioGroup`).
const PART_OF_ANOTHER = ['Radio'];
const exported = Object.keys(ui)
  .filter((k) => /^[A-Z][a-z][A-Za-z]*$/.test(k) && !PART_OF_ANOTHER.includes(k))
  .sort();

const text = (html: string): string =>
  html
    .replace(/<[^>]*>/g, '')
    .replaceAll('&#x27;', "'")
    .replaceAll('&quot;', '"')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&amp;', '&');

/** An independent reading of the README (a plain line scan, no shared code with the page builder): the section's first paragraph and its table body rows. */
function expected(name: string): { first: string; rows: string[][] } {
  const lines = README.split('\n');
  const at = lines.indexOf(`## ${name}`);
  expect(at, `README has no "## ${name}" section`).toBeGreaterThan(-1);
  const end = lines.findIndex((l, i) => i > at && l.startsWith('## '));
  const body = lines.slice(at + 1, end < 0 ? undefined : end);
  const from = body.findIndex((l) => l.trim() !== '');
  const to = body.findIndex((l, i) => i > from && l.trim() === '');
  const first = body.slice(from, to).join(' ').replaceAll('`', '');
  const table = body.filter((l) => l.startsWith('|')).slice(2);
  return { first, rows: table.map((l) => l.replace(/^\||\|$/g, '').split(/(?<!\\)\|/).map((c) => c.trim().replaceAll('\\|', '|').replaceAll('`', ''))) };
}

describe('the component docs pages', () => {
  it('has one page per discovered component, matching the ui package exports', () => {
    expect(COMPONENT_PAGES.map((p) => p.title).sort()).toEqual(exported);
    expect(COMPONENT_PAGES.map((p) => p.title)).toEqual(componentsOf(rows));
    expect(built.map((p) => p.title)).toEqual(COMPONENT_PAGES.map((p) => p.title));
    // the part-of mapping, written out: the Radio rows live in RadioGroup.rows.tsx and show on the RadioGroup page, never on a page of their own
    expect([...new Set(rows.filter((r) => r.file === 'RadioGroup.rows.tsx').map((r) => r.component))].sort()).toEqual(['Radio', 'RadioGroup']);
    expect(componentOfFile('RadioGroup.rows.tsx')).toBe('RadioGroup');
    expect(COMPONENT_PAGES.map((p) => p.title)).not.toContain('Radio');
    expect(COMPONENT_PAGES.every((p) => p.section === 'components' && p.slug === p.title.toLowerCase())).toBe(true);
    expect(COMPONENT_DOCS_PAGES).toEqual([COMPONENT_INDEX_PAGE, ...COMPONENT_PAGES]);
  });

  it('turns a removed rows file into a missing page, and the pin against the ui exports sees it', () => {
    const without = buildComponentPages(rows.filter((r) => r.file !== 'Button.rows.tsx'), README).map((p) => p.title).sort();
    expect(without).toEqual(exported.filter((n) => n !== 'Button'));
    expect(without).not.toEqual(exported);
  });

  for (const name of exported) {
    it(`${name}: shows its README section's first paragraph and every props row, and each example`, () => {
      const page = built.find((p) => p.title === name);
      expect(page, `no page for ${name}`).toBeDefined();
      const html = renderToStaticMarkup(page!.render());
      const want = expected(name);
      expect(text(/<p class="docs-lead">([\s\S]*?)<\/p>/.exec(html)?.[1] ?? '')).toBe(want.first);
      const props = html.slice(html.indexOf('<h2>Props</h2>'));
      const got = [...(/<tbody>([\s\S]*?)<\/tbody>/.exec(props)?.[1] ?? '').matchAll(/<tr>([\s\S]*?)<\/tr>/g)].map((tr) => [...tr[1]!.matchAll(/<td>([\s\S]*?)<\/td>/g)].map((td) => text(td[1]!)));
      expect(got).toEqual(want.rows);
      const examples = [...html.slice(0, html.indexOf('<h2>Props</h2>')).matchAll(/<figcaption>([\s\S]*?)<\/figcaption>/g)].map((m) => text(m[1]!));
      expect(examples).toEqual(rows.filter((r) => componentOfFile(r.file) === name).map((r) => r.state));
    });
  }

  it('fails with a clear message when a README section is missing, has no paragraph or has no table', () => {
    const cut = README.replace(/^## Button$/m, '## Not a heading');
    expect(() => buildComponentPages(rows, cut)).toThrow('component Button: the ui README has no `## Button` section');
    expect(() => parseReadmeSection('## X\n\n| a |\n|---|\n| b |\n', 'X')).toThrow('component X: its README section has no first paragraph');
    expect(() => parseReadmeSection('## X\n\nWords.\n', 'X')).toThrow('component X: its README section has no props table');
  });

  it('reads a heading only outside a code fence', () => {
    const fenced = '```md\n## Ghost\n\nWords.\n\n| a |\n|---|\n| b |\n```\n';
    expect(() => parseReadmeSection(fenced, 'Ghost')).toThrow('component Ghost: the ui README has no `## Ghost` section');
  });
});

describe('the component index', () => {
  const links = (html: string): { href: string; label: string }[] =>
    [...html.matchAll(/<a\s[^>]*href="([^"]*)"[^>]*>([\s\S]*?)<\/a>/g)].map((m) => ({ href: m[1]!.replaceAll('&amp;', '&'), label: text(m[2]!) }));

  it('links to every component page and only those', () => {
    const html = renderToStaticMarkup(COMPONENT_INDEX_PAGE.render());
    expect(links(html)).toEqual(COMPONENT_PAGES.map((p) => ({ href: pagePath(p), label: p.title })));
  });

  it('shows a dropped link as a difference from the page list', () => {
    const html = renderToStaticMarkup(<ComponentIndex pages={COMPONENT_PAGES.slice(1)} />);
    expect(links(html)).not.toEqual(COMPONENT_PAGES.map((p) => ({ href: pagePath(p), label: p.title })));
    expect(links(html)).toHaveLength(COMPONENT_PAGES.length - 1);
  });
});

const T = '|---|---|';
const fx = (name: string, readme: string) => parseReadmeSection(readme, name);

describe('the README section parser, on hand-written READMEs', () => {
  it('reads the paragraph and an escaped pipe, literally', () => {
    const r = fx('A', ['# T', '', '## A', '', 'First line', 'second line.', '', 'Another paragraph.', '', '| Prop | Type |', T, '| `x` | `a \\| b` |', '', '## B', ''].join('\n'));
    expect(r).toEqual({ description: 'First line second line.', header: ['Prop', 'Type'], rows: [['`x`', '`a | b`']] });
  });

  it('skips a fenced example table before the props table', () => {
    const r = fx('A', ['## A', '', 'Words.', '', '```md', '| fake | table |', T, '| no | no |', '```', '', '| Prop | Type |', T, '| real | yes |'].join('\n'));
    expect(r).toEqual({ description: 'Words.', header: ['Prop', 'Type'], rows: [['real', 'yes']] });
  });

  it('skips a fenced block that opens the section (its text is not the description)', () => {
    const r = fx('A', ['## A', '', '```', 'not the words', '```', '', 'The words.', '', '| P | T |', T, '| a | b |'].join('\n'));
    expect(r.description).toBe('The words.');
  });

  it('closes a fence only with the same marker: a tilde line does not close a backtick fence', () => {
    const md = ['## A', '', 'Words.', '', '```', '~~~', '## A', '| fake | t |', T, '| n | n |', '```', '', '| P | T |', T, '| a | b |'].join('\n');
    expect(fx('A', md).rows).toEqual([['a', 'b']]);
  });

  it('closes a four-backtick fence only with four or more: a three-backtick line stays inside', () => {
    const md = ['## A', '', 'Words.', '', '````md', '```', '| fake | t |', T, '| n | n |', '```', '````', '', '| P | T |', T, '| a | b |'].join('\n');
    expect(fx('A', md).rows).toEqual([['a', 'b']]);
  });

  it('refuses a duplicate heading, a missing separator row and a section with no table', () => {
    expect(() => fx('A', '## A\n\nW.\n\n| a |\n|-|\n| b |\n\n## A\n\nV.\n')).toThrow('component A: the ui README has 2 `## A` headings');
    expect(() => fx('A', '## A\n\nW.\n\n| P | T |\n| a | b |\n| c | d |\n')).toThrow('component A: its README props table has no separator row after the header');
    expect(() => fx('A', '## A\n\nW.\n\n| P | T |\n')).toThrow('component A: its README props table has no separator row after the header');
  });
});

const settled = async (el: ReturnType<(typeof COMPONENT_PAGES)[number]['render']>, onError: (e: unknown) => undefined = () => undefined): Promise<string> => {
  const { prelude } = await prerender(el, { onError });
  return text(await new Response(prelude).text());
};

const nameProp = (props: unknown): unknown => (typeof props === 'object' && props !== null ? Reflect.get(props, 'name') : undefined);

describe('the lazy path', () => {
  const one = { 'README.md': async () => README };

  it('loads a section from the README text, with literal errors', async () => {
    const page = await loadComponentPage(one, rows, 'Badge');
    expect([page.section, page.slug, page.title]).toEqual(['components', 'Badge', 'Badge']);
    await expect(loadComponentPage({}, rows, 'Badge')).rejects.toThrow('the ui README must match exactly once, matched 0');
    await expect(loadComponentPage({ a: one['README.md'], b: one['README.md'] }, rows, 'Badge')).rejects.toThrow('the ui README must match exactly once, matched 2');
    await expect(loadComponentPage({ a: async () => '# nothing\n' }, rows, 'Badge')).rejects.toThrow('component Badge: the ui README has no `## Badge` section');
    await expect(loadComponentPage(one, rows, 'Nope')).rejects.toThrow('component Nope: no rows file of that name');
  });

  it('renders the EXPORTED page to its final text: the README paragraph, not the fallback', async () => {
    const want = expected('Badge').first;
    const page = COMPONENT_PAGES.find((p) => p.slug === 'badge');
    expect(page).toBeDefined();
    const out = await settled(page!.render());
    expect(out).toContain(want);
    expect(out).not.toContain('Loading');
  });

  it('shows the fallback and reports the error when the loader rejects (prerender does not run error boundaries)', async () => {
    const bad = lazyComponentPages(rows, { 'README.md': async () => Promise.reject(new Error('gone')) }).find((p) => p.slug === 'badge')!;
    const seen: string[] = [];
    const out = await settled(bad.render(), (e) => {
      seen.push(e instanceof Error ? e.message : String(e));
      return undefined;
    });
    expect(seen).toContain('gone');
    expect(out).not.toContain(expected('Badge').first);
  });

  it('wraps every page in the boundary, named after its component', () => {
    for (const page of COMPONENT_PAGES) {
      const el = page.render();
      expect([el.type, nameProp(el.props)]).toEqual([SectionBoundary, page.title]);
    }
  });

  it('shows the error state visibly, naming the component', () => {
    const b = new SectionBoundary({ name: 'Badge', children: 'ok' });
    expect(renderToStaticMarkup(createElement(Fragment, null, b.render()))).toBe('ok');
    b.state = SectionBoundary.getDerivedStateFromError(new Error('gone'));
    expect(renderToStaticMarkup(createElement(Fragment, null, b.render()))).toBe('<p role="alert">Component Badge: the page could not be shown (gone).</p>');
    expect(SectionBoundary.getDerivedStateFromError('text').error?.message).toBe('text');
  });
});
