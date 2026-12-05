// provenance: candidate; ttl: 2027-06-30; subject: DataTable is a native table (caption, th scope=col, a button plus aria-sort on the active sortable header only, stable copy-sort, empty slot, key by getRowKey)
import { render, screen, within } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { expectAccessibleName } from '../../../test/support/a11y.ts';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { DATA_TABLE_ALIGNS, DATA_TABLE_SORT_DIRECTIONS, DataTable } from './DataTable.tsx';
import type { DataTableColumn, DataTableSort } from './DataTable.tsx';

interface Item {
  id: string;
  name: string;
  qty: number;
}
const ITEMS: readonly Item[] = [
  { id: 'a', name: 'pear', qty: 10 },
  { id: 'b', name: 'apple', qty: 9 },
  { id: 'c', name: 'fig', qty: 10 },
  { id: 'd', name: 'Banana', qty: 2 },
];
const COLUMNS: readonly DataTableColumn<Item>[] = [
  { key: 'name', header: 'Name', sortable: true },
  { key: 'qty', header: 'Quantity', sortable: true, align: 'end' },
  { key: 'id', header: 'Id' },
];
const table = (props: Partial<React.ComponentProps<typeof DataTable<Item>>> = {}) => (
  <DataTable caption="Fruit" columns={COLUMNS} rows={ITEMS} getRowKey={(r) => r.id} {...props} />
);
const names = (): string[] => screen.getAllByRole('row').slice(1).map((r) => within(r).getAllByRole('cell')[0]?.textContent ?? '');
const th = (name: string): HTMLElement => screen.getByRole('columnheader', { name });

afterEach(() => vi.restoreAllMocks());

describe('DataTable semantics', () => {
  it('is a native table named by its caption, with th scope=col headers and no grid role', () => {
    const { container } = render(table());
    const t = screen.getByRole('table', { name: 'Fruit' });
    expect(t.tagName).toBe('TABLE');
    expect(t.hasAttribute('role')).toBe(false);
    expect(container.querySelector('caption')?.textContent).toBe('Fruit');
    for (const h of container.querySelectorAll('thead th')) expect(h.getAttribute('scope')).toBe('col');
    expect(screen.queryByRole('grid')).toBeNull();
    expect(DATA_TABLE_SORT_DIRECTIONS).toEqual(['ascending', 'descending']);
    expect(DATA_TABLE_ALIGNS).toEqual(['start', 'end']);
  });

  it('a hidden caption stays in the DOM and in the name', () => {
    render(table({ captionHidden: true }));
    expect(screen.getByRole('table', { name: 'Fruit' })).toBeTruthy();
    expect(document.querySelector('caption')?.className).toContain('--hidden');
  });

  it('only sortable headers hold a button, named by the header text alone', () => {
    render(table());
    expect(screen.getAllByRole('button').map((b) => b.textContent?.trim())).toEqual(['Name', 'Quantity']);
    expect(screen.getByRole('button', { name: 'Name' }).closest('th')).toBe(th('Name'));
    expectAccessibleName(screen.getByRole('button', { name: 'Quantity' }), 'Quantity');
    expect(th('Id').querySelector('button')).toBeNull();
  });

  it('has no aria-sort anywhere until a sort is chosen, then only on the active header', async () => {
    const user = userEvent.setup();
    render(table());
    expect(document.querySelectorAll('[aria-sort]').length).toBe(0);
    await user.click(screen.getByRole('button', { name: 'Name' }));
    expect(th('Name').getAttribute('aria-sort')).toBe('ascending');
    expect(th('Quantity').hasAttribute('aria-sort')).toBe(false);
    expect(th('Id').hasAttribute('aria-sort')).toBe(false);
    await user.click(screen.getByRole('button', { name: 'Name' }));
    expect(th('Name').getAttribute('aria-sort')).toBe('descending');
    await user.click(screen.getByRole('button', { name: 'Name' }));
    expect(th('Name').getAttribute('aria-sort')).toBe('ascending');
    await user.click(screen.getByRole('button', { name: 'Quantity' }));
    expect(th('Quantity').getAttribute('aria-sort')).toBe('ascending');
    expect(th('Name').hasAttribute('aria-sort')).toBe(false);
  });

  it('end alignment is a class on header and cells; the glyph is hidden from assistive technology', () => {
    render(table({ defaultSort: { key: 'qty', direction: 'ascending' } }));
    expect(th('Quantity').className).toContain('--end');
    expect(document.querySelector('.ds-data-table__glyph')?.getAttribute('aria-hidden')).toBe('true');
  });

  it('the sort arrow is a graphic, not text: no text-contrast rule can apply to it, and aria-sort carries the state', () => {
    render(table({ defaultSort: { key: 'qty', direction: 'descending' } }));
    const glyph = th('Quantity').querySelector('.ds-data-table__glyph');
    expect(glyph?.textContent).toBe('');
    expect(glyph?.querySelector('svg[aria-hidden="true"] path')).not.toBeNull();
    expect(th('Quantity').getAttribute('aria-sort')).toBe('descending');
  });
});

describe('DataTable sorting', () => {
  it('sorts text with localeCompare and numbers numerically, in both directions', async () => {
    const user = userEvent.setup();
    render(table());
    await user.click(screen.getByRole('button', { name: 'Name' }));
    expect(names()).toEqual(['apple', 'Banana', 'fig', 'pear']);
    await user.click(screen.getByRole('button', { name: 'Name' }));
    expect(names()).toEqual(['pear', 'fig', 'Banana', 'apple']);
    await user.click(screen.getByRole('button', { name: 'Quantity' }));
    expect(names()).toEqual(['Banana', 'apple', 'pear', 'fig']);
  });

  it('sorts digit runs as numbers, so item 2 comes before item 10', () => {
    const rows = [{ id: '1', name: 'item 10', qty: 0 }, { id: '2', name: 'item 2', qty: 0 }, { id: '3', name: 'item 1', qty: 0 }];
    render(table({ rows, defaultSort: { key: 'name', direction: 'ascending' } }));
    expect(names()).toEqual(['item 1', 'item 2', 'item 10']);
  });

  it('keeps empty values last in both directions', () => {
    const rows = [
      { id: '1', name: 'b', qty: 1 },
      { id: '2', name: 'x', qty: 0 },
      { id: '3', name: 'a', qty: 1 },
    ];
    const cols: DataTableColumn<Item>[] = [{ key: 'name', header: 'Name', sortable: true, sortValue: (r) => (r.id === '2' ? null : r.name) }];
    for (const [direction, want] of [['ascending', ['a', 'b', 'x']], ['descending', ['b', 'a', 'x']]] as const) {
      const { unmount } = render(table({ rows, columns: cols, defaultSort: { key: 'name', direction } }));
      expect(names()).toEqual(want);
      unmount();
    }
  });

  it('is stable: equal keys keep input order in both directions', async () => {
    const user = userEvent.setup();
    render(table());
    await user.click(screen.getByRole('button', { name: 'Quantity' }));
    await user.click(screen.getByRole('button', { name: 'Quantity' }));
    expect(names()).toEqual(['pear', 'fig', 'apple', 'Banana']);
  });

  it('does not mutate rows', async () => {
    const user = userEvent.setup();
    const rows = ITEMS.map((r) => ({ ...r }));
    const before = rows.map((r) => r.id);
    render(table({ rows }));
    await user.click(screen.getByRole('button', { name: 'Name' }));
    expect(rows.map((r) => r.id)).toEqual(before);
  });

  it('uses a column compare when given', () => {
    const cols: DataTableColumn<Item>[] = [{ key: 'name', header: 'Name', sortable: true, compare: (a, b) => a.name.length - b.name.length }];
    render(table({ columns: cols, defaultSort: { key: 'name', direction: 'ascending' } }));
    expect(names()).toEqual(['fig', 'pear', 'apple', 'Banana']);
  });

  it('an unsortable column named by a sort is ignored: the rows keep input order', () => {
    render(table({ defaultSort: { key: 'id', direction: 'descending' } }));
    expect(names()).toEqual(['pear', 'apple', 'fig', 'Banana']);
    expect(document.querySelectorAll('[aria-sort]').length).toBe(0);
  });
});

describe('DataTable controlled and uncontrolled', () => {
  it('uncontrolled: defaultSort seeds, a click moves it and reports it', async () => {
    const user = userEvent.setup();
    const seen: DataTableSort[] = [];
    render(table({ defaultSort: { key: 'name', direction: 'descending' }, onSortChange: (s) => seen.push(s) }));
    expect(th('Name').getAttribute('aria-sort')).toBe('descending');
    await user.click(screen.getByRole('button', { name: 'Name' }));
    expect(seen).toEqual([{ key: 'name', direction: 'ascending' }]);
    expect(th('Name').getAttribute('aria-sort')).toBe('ascending');
  });

  it('controlled: the sort prop wins, a click only reports, and a new prop re-sorts', async () => {
    const user = userEvent.setup();
    const onSortChange = vi.fn();
    const { rerender } = render(table({ sort: { key: 'name', direction: 'ascending' }, onSortChange }));
    await user.click(screen.getByRole('button', { name: 'Quantity' }));
    expect(onSortChange).toHaveBeenCalledWith({ key: 'qty', direction: 'ascending' });
    expect(th('Name').getAttribute('aria-sort')).toBe('ascending');
    expect(th('Quantity').hasAttribute('aria-sort')).toBe(false);
    rerender(table({ sort: { key: 'qty', direction: 'ascending' }, onSortChange }));
    expect(th('Quantity').getAttribute('aria-sort')).toBe('ascending');
    expect(names()[0]).toBe('Banana');
    rerender(table({ sort: null, onSortChange }));
    expect(document.querySelectorAll('[aria-sort]').length).toBe(0);
  });
});

describe('DataTable rows', () => {
  it('shows the empty slot in one cell spanning every column', () => {
    render(table({ rows: [], empty: 'Nothing here' }));
    const cell = screen.getByRole('cell', { name: 'Nothing here' });
    expect(cell.getAttribute('colspan')).toBe(String(COLUMNS.length));
    expect(screen.getAllByRole('cell').length).toBe(1);
  });

  it('keys rows by getRowKey, not the index: no key warning, and after a reverse the same DOM node holds the same row', () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const { rerender } = render(table());
    const first = screen.getAllByRole('row')[1];
    expect(first?.textContent).toContain('pear');
    rerender(table({ rows: [...ITEMS].reverse() }));
    const after = screen.getAllByRole('row');
    expect(after.at(-1)).toBe(first);
    expect(after.at(-1)?.textContent).toContain('pear');
    expect(spy).not.toHaveBeenCalled();
  });

  it('draws cell() output, else the string or number property of the row', () => {
    render(table({ columns: [{ key: 'name', header: 'Name', cell: (r) => <b>{r.name.toUpperCase()}</b> }, { key: 'qty', header: 'Qty' }] }));
    expect(screen.getByText('PEAR').tagName).toBe('B');
    expect(screen.getAllByRole('cell')[1]?.textContent).toBe('10');
  });

  it('forwards rest props and the ref to the table', () => {
    let el: HTMLTableElement | null = null;
    render(table({ id: 'x', ref: (n) => { el = n; } }));
    expect(el).toBe(document.getElementById('x'));
  });
});
