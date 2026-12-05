import { useState } from 'react';
import { Badge, DataTable, EmptyState, Pagination, Skeleton } from '@ds-scope/ui';
import type { DataTableSort } from '@ds-scope/ui';

interface Order {
  readonly id: string;
  readonly customer: string;
  readonly status: string;
  readonly total: number;
}

const ORDERS: readonly Order[] = [
  { id: 'o-1', customer: 'Ada', status: 'Paid', total: 120 },
  { id: 'o-2', customer: 'Grace', status: 'Open', total: 75 },
  { id: 'o-3', customer: 'Alan', status: 'Paid', total: 310 },
  { id: 'o-4', customer: 'Edsger', status: 'Open', total: 42 },
  { id: 'o-5', customer: 'Barbara', status: 'Paid', total: 88 },
  { id: 'o-6', customer: 'Donald', status: 'Open', total: 205 },
];
const PER_PAGE = 3;

const COLUMNS = [
  { key: 'customer', header: 'Customer', sortable: true },
  { key: 'status', header: 'Status', sortable: true, cell: (r: Order) => <Badge>{r.status}</Badge> , sortValue: (r: Order) => r.status },
  { key: 'total', header: 'Total', sortable: true, align: 'end' as const },
];

function ordered(rows: readonly Order[], sort: DataTableSort | null): readonly Order[] {
  if (sort === null) return rows;
  const dir = sort.direction === 'ascending' ? 1 : -1;
  const read = (r: Order): string | number => (sort.key === 'total' ? r.total : sort.key === 'status' ? r.status : r.customer);
  return [...rows].sort((a, b) => {
    const x = read(a);
    const y = read(b);
    return (typeof x === 'number' && typeof y === 'number' ? x - y : String(x).localeCompare(String(y))) * dir;
  });
}

/** The loaded list. Sorting happens over every row first and the page is cut from that, so a page never shows its own sort only. */
export function OrdersList({ rows = ORDERS }: { readonly rows?: readonly Order[] }) {
  const [sort, setSort] = useState<DataTableSort | null>(null);
  const [page, setPage] = useState(1);
  const pageCount = Math.ceil(rows.length / PER_PAGE);
  const shown = ordered(rows, sort).slice((page - 1) * PER_PAGE, page * PER_PAGE);
  return (
    <div>
      <DataTable
        caption="Orders"
        columns={COLUMNS}
        rows={shown}
        getRowKey={(r) => r.id}
        sort={sort}
        onSortChange={setSort}
        empty={<EmptyState heading="No orders" headingLevel={3} description="Orders appear here once a customer pays." />}
      />
      <Pagination aria-label="Orders pages" page={page} pageCount={pageCount} onPageChange={setPage} />
    </div>
  );
}

/** The loading state: the region is <code>aria-busy</code>, ONE status message announces it, and the placeholders are decorative. */
export function OrdersLoading() {
  return (
    <div aria-busy="true">
      <p role="status">Loading orders…</p>
      <Skeleton shape="text" />
      <Skeleton shape="text" />
      <Skeleton shape="rectangle" />
    </div>
  );
}

export function DataListPage() {
  return (
    <div>
      <p>
        Use this pattern for a list a person scans, compares and pages through: orders, members, invoices. Use a plain list for a few items and no
        comparison, and a card for one record.
      </p>
      <h2>The accessibility contract</h2>
      <ul>
        <li>The table is a native <code>table</code> named by its required <code>caption</code>, with <code>th scope="col"</code> headers.</li>
        <li>A sortable header holds a real button; the active header, and only it, carries <code>aria-sort</code>, and the arrow is <code>aria-hidden</code>, so the state is never colour alone. The table does not announce a change of sort by itself.</li>
        <li>Pagination is a <code>nav</code> named by its required <code>aria-label</code>; the current page has <code>aria-current="page"</code> and the page controls are named <code>Page n</code> and the end controls <code>Previous page</code> and <code>Next page</code>.</li>
        <li>Skeleton is <code>aria-hidden</code> and says nothing. The region being loaded carries <code>aria-busy="true"</code> and the page renders one status message for it, because <code>aria-busy</code> alone announces nothing in most screen readers.</li>
        <li>EmptyState is a heading, a description and, if the caller passes one, an action. Pick its heading level from where it sits in the page.</li>
      </ul>
      <h2>The loaded state</h2>
      <OrdersList />
      <h2>The loading state</h2>
      <OrdersLoading />
      <h2>The empty state</h2>
      <EmptyState heading="No orders yet" headingLevel={3} description="Orders appear here once a customer pays." />
    </div>
  );
}
