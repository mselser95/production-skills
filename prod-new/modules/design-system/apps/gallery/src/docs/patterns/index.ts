import { createElement } from 'react';
import type { DocsPage } from '../pages.ts';
import { AppShellPage } from './AppShell.page.tsx';
import { DataListPage } from './DataList.page.tsx';
import { FormPage } from './Form.page.tsx';

// The pattern pages. T-docs-e2e registers this list in src/docs/pages.ts; this file does not touch the registry.
export const PATTERN_PAGES: readonly DocsPage[] = [
  { section: 'patterns', slug: 'form', title: 'Form', render: () => createElement(FormPage) },
  { section: 'patterns', slug: 'data-list', title: 'DataList', render: () => createElement(DataListPage) },
  { section: 'patterns', slug: 'app-shell', title: 'AppShell', render: () => createElement(AppShellPage) },
];
