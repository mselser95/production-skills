import { createElement, lazy, Suspense } from 'react';
import type { ReactElement } from 'react';
import { discover } from '../../discover.ts';
import type { GalleryRow } from '../../discover.ts';
import type { DocsPage } from '../pages.ts';
import { ComponentIndex } from './ComponentIndex.tsx';
import { buildComponentPage, componentsOf } from './ComponentPage.tsx';
import { SectionBoundary } from './SectionBoundary.tsx';

// The README is 148 KB: it is loaded ONLY when a component page is opened, as its own chunk (a lazy glob, never part of the entry bundle).
// Typing it takes one overload of `ImportMeta.glob` beside the app's own (src/env.d.ts, outside this task's files; the bundler's own client types cannot be used, they declare `glob` again).
// It is global because TypeScript has no other way to type `import.meta`; it adds one signature, for the lazy `?raw` form, and changes none that exists.
declare global {
  interface ImportMeta {
    glob(pattern: string, options: { readonly query: '?raw'; readonly import: 'default' }): Record<string, () => Promise<string>>;
  }
}

export type ReadmeLoaders = Readonly<Record<string, () => Promise<string>>>;

/** The page of `name`, built from the README the loaders give. Throws when the loaders are not exactly one, or the README has no section for `name`. */
export async function loadComponentPage(loaders: ReadmeLoaders, rows: readonly GalleryRow[], name: string): Promise<DocsPage> {
  const all = Object.values(loaders);
  const load = all[0];
  if (all.length !== 1 || load === undefined) throw new Error(`the ui README must match exactly once, matched ${all.length}`);
  return buildComponentPage(rows, await load(), name);
}

/** One lazy page per rows file: its section is read when the page opens, and a failure shows in the page (SectionBoundary), never as a blank. */
export function lazyComponentPages(rows: readonly GalleryRow[], loaders: ReadmeLoaders): DocsPage[] {
  return componentsOf(rows).map((name): DocsPage => {
    const Body = lazy(async () => {
      const page = await loadComponentPage(loaders, rows, name);
      return { default: () => page.render() };
    });
    const render = (): ReactElement => createElement(SectionBoundary, { name, key: name }, createElement(Suspense, { fallback: createElement('p', null, 'Loading') }, createElement(Body)));
    return { section: 'components', slug: name.toLowerCase(), title: name, render };
  });
}

/** One lazy page per discovered rows file. The tests build the same pages with `buildComponentPages` and the README text. */
export const COMPONENT_PAGES: readonly DocsPage[] = lazyComponentPages(discover(), import.meta.glob('../../../../../packages/ui/README.md', { query: '?raw', import: 'default' }));

/** The index page of the section: a link to every component page, and only those. */
export const COMPONENT_INDEX_PAGE: DocsPage = {
  section: 'components',
  slug: 'index',
  title: 'All components',
  render: () => createElement(ComponentIndex, { pages: COMPONENT_PAGES }),
};

/** Everything this task adds to the registry, in order: the index, then one page per component. */
export const COMPONENT_DOCS_PAGES: readonly DocsPage[] = [COMPONENT_INDEX_PAGE, ...COMPONENT_PAGES];
