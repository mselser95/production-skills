import { useState } from 'react';
import type { ComponentPropsWithRef, Key, ReactNode } from 'react';
import { cx } from '../../internal/cx.ts';
import './DataTable.css';

/** The two sort directions, in the order a click cycles through them. */
export const DATA_TABLE_SORT_DIRECTIONS = ['ascending', 'descending'] as const;
export type DataTableSortDirection = (typeof DATA_TABLE_SORT_DIRECTIONS)[number];

/** Where a column's content sits on the inline axis. Use `end` for numbers. */
export const DATA_TABLE_ALIGNS = ['start', 'end'] as const;
export type DataTableAlign = (typeof DATA_TABLE_ALIGNS)[number];

export interface DataTableSort {
  readonly key: string;
  readonly direction: DataTableSortDirection;
}

/** The value a default comparison reads: numbers compare numerically, strings with `localeCompare`; `null` and `undefined` sort last in both directions. */
export type DataTableSortValue = string | number | null | undefined;

export interface DataTableColumn<Row> {
  /** Identifies the column in `sort`. Also the property of the row the default cell and the default comparison read. */
  key: string;
  /** The column header text. */
  header: ReactNode;
  /** The cell content. Without it the cell shows the row's property named `key`, when that is a string or a number. */
  cell?: (row: Row) => ReactNode;
  /** Gives the header a sort button. */
  sortable?: boolean;
  align?: DataTableAlign;
  /** The value the default comparison reads. Without it, the row's property named `key`. Ignored when `compare` is given. */
  sortValue?: (row: Row) => DataTableSortValue;
  /** Orders two rows ascending; descending reverses it. Replaces the default comparison. */
  compare?: (a: Row, b: Row) => number;
}

export type DataTableProps<Row extends object> = Omit<ComponentPropsWithRef<'table'>, 'children'> & {
  /** The table's accessible name, drawn as its `<caption>`. Required. */
  caption: ReactNode;
  /** Draw the caption for assistive technology only. */
  captionHidden?: boolean;
  columns: readonly DataTableColumn<Row>[];
  rows: readonly Row[];
  /** A stable identity per row. Never the index: a sorted table moves its rows. */
  getRowKey: (row: Row) => Key;
  /** The sort, CONTROLLED: give `onSortChange` too. `null` is "no sort". The component still orders the rows by it. */
  sort?: DataTableSort | null;
  /** The sort an uncontrolled table starts with. */
  defaultSort?: DataTableSort | null;
  /** Called with the next sort when a sort button is clicked. */
  onSortChange?: (sort: DataTableSort) => void;
  /** Shown in one full-width cell when `rows` is empty. */
  empty?: ReactNode;
};

const own = (row: object, key: string): unknown => Reflect.get(row, key);
const plain = (value: unknown): DataTableSortValue => (typeof value === 'string' || typeof value === 'number' ? value : undefined);

const isNone = (v: DataTableSortValue): v is null | undefined => v === null || v === undefined;

/** Two present values: numbers numerically, anything else as text with digit runs compared as numbers ("item 2" before "item 10"). */
function compareValues(a: string | number, b: string | number): number {
  if (typeof a === 'number' && typeof b === 'number') return a < b ? -1 : a > b ? 1 : 0;
  return String(a).localeCompare(String(b), undefined, { numeric: true });
}

function ordered<Row extends object>(rows: readonly Row[], column: DataTableColumn<Row> | undefined, direction: DataTableSortDirection): readonly Row[] {
  if (column === undefined) return rows;
  const { compare, sortValue, key } = column;
  const read = sortValue ?? ((r: Row) => plain(own(r, key)));
  const sign = direction === 'ascending' ? 1 : -1;
  const order = (a: Row, b: Row): number => {
    if (compare) return sign * compare(a, b);
    const x = read(a);
    const y = read(b);
    // An empty value sorts last in BOTH directions, so it is never multiplied by the sign.
    if (isNone(x) || isNone(y)) return isNone(x) === isNone(y) ? 0 : isNone(x) ? 1 : -1;
    return sign * compareValues(x, y);
  };
  // A copy: `rows` is the caller's. Array.prototype.sort is stable, and a tie keeps its input order in both directions.
  return [...rows].sort(order);
}

/** The sort arrow: a decorative triangle drawn as a graphic (no text, so no text-contrast rule applies; the th's `aria-sort` is the state). It paints with the button's text colour. */
const GLYPH = {
  ascending: <path fill="currentColor" d="M4 0 8 8H0z" />,
  descending: <path fill="currentColor" d="M0 0h8L4 8z" />,
} as const;

/**
 * A data table on a native `<table>` (the W3C APG "Sortable Table" pattern): a `<caption>`, `<th scope="col">` headers, and for a sortable column a
 * `<button>` inside the header, whose `<th>` carries `aria-sort` ONLY while it is the active sort. A click sorts ascending, then descending, then
 * ascending again. The sort is controlled (`sort` + `onSortChange`) or not (`defaultSort`); either way the component orders a COPY of `rows`.
 * No grid role, no virtualisation.
 */
export function DataTable<Row extends object>({
  caption,
  captionHidden = false,
  columns,
  rows,
  getRowKey,
  sort,
  defaultSort = null,
  onSortChange,
  empty,
  className,
  ref,
  ...rest
}: DataTableProps<Row>) {
  const [kept, setOwn] = useState<DataTableSort | null>(defaultSort);
  const active = sort === undefined ? kept : sort;
  const activeColumn = active === null ? undefined : columns.find((c) => c.key === active.key && c.sortable === true);
  const shown = ordered(rows, activeColumn, active?.direction ?? 'ascending');

  const click = (key: string): void => {
    const next: DataTableSort = { key, direction: active?.key === key && active.direction === 'ascending' ? 'descending' : 'ascending' };
    if (sort === undefined) setOwn(next);
    onSortChange?.(next);
  };

  return (
    <table {...rest} ref={ref} className={cx('ds-data-table', className)}>
      <caption className={cx('ds-data-table__caption', captionHidden && 'ds-data-table__caption--hidden')}>{caption}</caption>
      <thead>
        <tr>
          {columns.map((column) => {
            const align = column.align === 'end' ? 'ds-data-table__cell--end' : undefined;
            if (column.sortable !== true) {
              return (
                <th key={column.key} scope="col" className={cx('ds-data-table__th', align)}>
                  {column.header}
                </th>
              );
            }
            const direction = activeColumn === column && active !== null ? active.direction : undefined;
            return (
              <th key={column.key} scope="col" aria-sort={direction} className={cx('ds-data-table__th', align)}>
                <button type="button" className="ds-data-table__sort" onClick={() => click(column.key)}>
                  {column.header}
                  <span className="ds-data-table__glyph" aria-hidden="true">
                    {direction === undefined ? null : (
                      <svg className="ds-data-table__arrow" viewBox="0 0 8 8" focusable="false" aria-hidden="true">
                        {GLYPH[direction]}
                      </svg>
                    )}
                  </span>
                </button>
              </th>
            );
          })}
        </tr>
      </thead>
      <tbody>
        {shown.length === 0 ? (
          <tr>
            <td colSpan={Math.max(1, columns.length)} className="ds-data-table__empty">
              {empty}
            </td>
          </tr>
        ) : (
          shown.map((row) => (
            <tr key={getRowKey(row)}>
              {columns.map((column) => (
                <td key={column.key} className={cx('ds-data-table__td', column.align === 'end' && 'ds-data-table__cell--end')}>
                  {column.cell ? column.cell(row) : plain(own(row, column.key))}
                </td>
              ))}
            </tr>
          ))
        )}
      </tbody>
    </table>
  );
}
