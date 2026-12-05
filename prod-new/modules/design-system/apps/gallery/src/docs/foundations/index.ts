import { createElement } from 'react';
import type { DocsPage } from '../pages.ts';
import { ColorPage } from './Color.page.tsx';
import { SpacingPage } from './Spacing.page.tsx';
import { TokensPage } from './Tokens.page.tsx';
import { TypePage } from './Type.page.tsx';

/** The foundations pages beyond the seeded overview. The registry (pages.ts) lists these; this folder only exports them. */
export const FOUNDATIONS_PAGES: readonly DocsPage[] = [
  { section: 'foundations', slug: 'color', title: 'Color', render: () => createElement(ColorPage) },
  { section: 'foundations', slug: 'type', title: 'Type', render: () => createElement(TypePage) },
  { section: 'foundations', slug: 'spacing', title: 'Spacing', render: () => createElement(SpacingPage) },
  { section: 'foundations', slug: 'tokens', title: 'Tokens', render: () => createElement(TokensPage) },
];
