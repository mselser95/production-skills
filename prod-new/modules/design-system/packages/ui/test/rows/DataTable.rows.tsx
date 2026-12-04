import type { ComponentPropsWithRef } from 'react';
import { DataTable } from '../../src/components/DataTable/DataTable.tsx';
import type { DataTableColumn, DataTableProps } from '../../src/components/DataTable/DataTable.tsx';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// The table declares one callback of its own: onSortChange (the native table has none).
export const callbacks = declareCallbacks<DataTableProps<Item>, ComponentPropsWithRef<'table'>>()(['onSortChange']);

// The component writes no attribute on the table itself (aria-sort rides on the header cells), so a caller may override none.
export const overridable: Overridable = {};

interface Item {
  id: string;
  name: string;
  qty: number;
}
const ITEMS: readonly Item[] = [
  { id: 'a', name: 'Pear', qty: 10 },
  { id: 'b', name: 'Apple', qty: 9 },
];
const COLUMNS: readonly DataTableColumn<Item>[] = [
  { key: 'name', header: 'Name', sortable: true },
  { key: 'qty', header: 'Quantity', sortable: true, align: 'end' },
  { key: 'id', header: 'Id' },
];
const base = { caption: 'Fruit', columns: COLUMNS, getRowKey: (r: Item) => r.id };

export const rows: readonly Row[] = [
  { component: 'DataTable', state: 'unsorted, sortable headers', render: (spy) => <DataTable {...base} rows={ITEMS} onSortChange={spy('onSortChange')} /> },
  { component: 'DataTable', state: 'sorted descending by a numeric column', render: () => <DataTable {...base} rows={ITEMS} defaultSort={{ key: 'qty', direction: 'descending' }} /> },
  { component: 'DataTable', state: 'controlled sort', render: () => <DataTable {...base} rows={ITEMS} sort={{ key: 'name', direction: 'ascending' }} onSortChange={() => undefined} /> },
  { component: 'DataTable', state: 'empty, with the empty slot', render: () => <DataTable {...base} rows={[]} empty="No fruit yet" /> },
  { component: 'DataTable', state: 'hidden caption', render: () => <DataTable {...base} rows={ITEMS} captionHidden /> },
];
