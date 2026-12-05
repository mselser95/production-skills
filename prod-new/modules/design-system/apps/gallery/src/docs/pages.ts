import { createElement } from 'react';
import type { ReactElement } from 'react';
import { pageUrl } from '../routes.ts';
import { COMPONENT_DOCS_PAGES } from './components/index.ts';
import { FOUNDATIONS_PAGES } from './foundations/index.ts';
import { PATTERN_PAGES } from './patterns/index.ts';

// The page registry of the docs site. A page is registered HERE and nowhere else: the layout builds its navigation from this list and the
// router resolves addresses against it, so a page that is not listed has no route and no link. Later tasks add their pages to PAGES.
export const SECTIONS = [
  { id: 'foundations', title: 'Foundations' },
  { id: 'components', title: 'Components' },
  { id: 'patterns', title: 'Patterns' },
] as const;
export type SectionId = (typeof SECTIONS)[number]['id'];

export interface DocsPage {
  readonly section: SectionId;
  readonly slug: string;
  readonly title: string;
  readonly render: () => ReactElement;
}

const intro = (text: string) => (): ReactElement => createElement('p', null, text);

export const PAGES: readonly DocsPage[] = [
  { section: 'foundations', slug: 'overview', title: 'Overview', render: intro('The tokens and rules every component is built on.') },
  ...FOUNDATIONS_PAGES,
  { section: 'components', slug: 'overview', title: 'Overview', render: intro('Every component of the ui package, with its states.') },
  ...COMPONENT_DOCS_PAGES,
  { section: 'patterns', slug: 'overview', title: 'Overview', render: intro('How components combine into whole screens.') },
  ...PATTERN_PAGES,
];

export function findPage(section: string, slug: string, pages: readonly DocsPage[] = PAGES): DocsPage | undefined {
  return pages.find((p) => p.section === section && p.slug === slug);
}

export const pagePath = (p: DocsPage): string => pageUrl(p.section, p.slug);
