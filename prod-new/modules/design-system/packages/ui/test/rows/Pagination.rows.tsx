import type { ComponentPropsWithRef } from 'react';
import { Pagination } from '../../src/index.ts';
import type { PaginationProps } from '../../src/index.ts';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// The one callback a row passes a spy for: the component declares onPageChange itself.
export const callbacks = declareCallbacks<PaginationProps, ComponentPropsWithRef<'nav'>>()(['onPageChange']);

// A caller may override none of the attributes the component owns (the landmark role and the pages' current state).
export const overridable: Overridable = {};

const href = (page: number): string => `#page-${page}`;

export const rows: readonly Row[] = [
  { component: 'Pagination', state: 'buttons, a page in the middle, both gaps', render: (spy) => <Pagination aria-label="Results pages" page={10} pageCount={20} onPageChange={spy('onPageChange')} /> },
  { component: 'Pagination', state: 'buttons, first page: previous is disabled', render: (spy) => <Pagination aria-label="Results pages" page={1} pageCount={5} onPageChange={spy('onPageChange')} /> },
  { component: 'Pagination', state: 'buttons, last page: next is disabled', render: (spy) => <Pagination aria-label="Results pages" page={5} pageCount={5} onPageChange={spy('onPageChange')} /> },
  { component: 'Pagination', state: 'a single page: both ends disabled', render: (spy) => <Pagination aria-label="Results pages" page={1} pageCount={1} onPageChange={spy('onPageChange')} /> },
  { component: 'Pagination', state: 'links built from an address function', render: () => <Pagination aria-label="Article pages" page={3} pageCount={8} hrefForPage={href} /> },
];
