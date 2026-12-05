// provenance: candidate; ttl: 2027-06-30; subject: Pagination is a named nav landmark holding a list of page controls, the current page has aria-current=page, previous and next are disabled at the ends, gaps are hidden, pages are links or buttons by prop, invalid page or pageCount throw, and the window of shown numbers is pinned by table
import { render, screen, within } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { createRef } from 'react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { expectAccessibleName } from '../../../test/support/a11y.ts';
import { Pagination, paginationWindow } from './Pagination.tsx';
import type { PaginationItem } from './Pagination.tsx';

const S = 'start-ellipsis';
const E = 'end-ellipsis';

describe('paginationWindow (which numbers show)', () => {
  const table: readonly (readonly [string, number, number, number | undefined, number | undefined, PaginationItem[]])[] = [
    ['one page', 1, 1, undefined, undefined, [1]],
    ['two pages', 1, 2, undefined, undefined, [1, 2]],
    ['five pages fit whole, first', 1, 5, undefined, undefined, [1, 2, 3, 4, 5]],
    ['seven pages fit whole, first', 1, 7, undefined, undefined, [1, 2, 3, 4, 5, 6, 7]],
    ['seven pages fit whole, last', 7, 7, undefined, undefined, [1, 2, 3, 4, 5, 6, 7]],
    ['ten pages, first: end gap only', 1, 10, undefined, undefined, [1, 2, 3, 4, 5, E, 10]],
    ['ten pages, 4th: still no start gap', 4, 10, undefined, undefined, [1, 2, 3, 4, 5, E, 10]],
    ['ten pages, 5th: both gaps', 5, 10, undefined, undefined, [1, S, 4, 5, 6, E, 10]],
    ['ten pages, 7th: start gap only', 7, 10, undefined, undefined, [1, S, 6, 7, 8, 9, 10]],
    ['ten pages, last', 10, 10, undefined, undefined, [1, S, 6, 7, 8, 9, 10]],
    ['two siblings, middle', 10, 20, 2, undefined, [1, S, 8, 9, 10, 11, 12, E, 20]],
    ['two siblings, first', 1, 20, 2, undefined, [1, 2, 3, 4, 5, 6, 7, E, 20]],
    ['no siblings, no boundary', 3, 5, 0, 0, [S, 3, E]],
    ['two boundary pages', 10, 20, 1, 2, [1, 2, S, 9, 10, 11, E, 19, 20]],
  ];
  it.each(table)('%s: page %i of %i', (_name, page, count, siblings, boundary, expected) => {
    expect(paginationWindow(page, count, siblings, boundary)).toEqual(expected);
  });

  it('is as long for the first page as for any other once the window is full (the control does not change size)', () => {
    const lengths = new Set(Array.from({ length: 30 }, (_, i) => paginationWindow(i + 1, 30).length));
    expect(lengths).toEqual(new Set([7]));
  });

  it('never lists a number twice, out of order or outside 1..pageCount', () => {
    for (let count = 1; count <= 15; count++) {
      for (let page = 1; page <= count; page++) {
       for (let siblings = 0; siblings <= 2; siblings++) {
        for (let boundary = 0; boundary <= 2; boundary++) {
        const numbers = paginationWindow(page, count, siblings, boundary).filter((item): item is number => typeof item === 'number');
        expect(numbers).toContain(page);
        expect(numbers).toEqual([...new Set(numbers)].sort((a, b) => a - b));
        expect(numbers.every((n) => n >= 1 && n <= count)).toBe(true);
        }
       }
      }
    }
  });

  it.each([
    ['NaN page', Number.NaN, 5],
    ['fractional page', 2.5, 5],
    ['Infinity page', Number.POSITIVE_INFINITY, 5],
    ['page 0', 0, 5],
    ['page past the end', 6, 5],
    ['negative page', -1, 5],
    ['NaN count', 1, Number.NaN],
    ['fractional count', 1, 5.5],
    ['zero count', 1, 0],
    ['Infinity count', 1, Number.POSITIVE_INFINITY],
  ])('throws a RangeError for %s', (_name, page, count) => {
    expect(() => paginationWindow(page, count)).toThrow(RangeError);
  });

  it('throws for a negative or fractional sibling or boundary count', () => {
    expect(() => paginationWindow(1, 5, -1)).toThrow(RangeError);
    expect(() => paginationWindow(1, 5, 1, 0.5)).toThrow(RangeError);
    expect(() => paginationWindow(1, 5, Number.NaN)).toThrow(RangeError);
  });
});

describe('Pagination landmark and list', () => {
  it('is a <nav> named by its required label, holding a list', () => {
    render(<Pagination aria-label="Results pages" page={2} pageCount={5} onPageChange={() => {}} />);
    const nav = screen.getByRole('navigation', { name: 'Results pages' });
    expect(nav.tagName).toBe('NAV');
    expect(within(nav).getByRole('list')).toBeTruthy();
  });

  it('keeps its own role: a caller role is not applied', () => {
    const owned = { role: 'tablist', 'aria-labelledby': 'elsewhere' };
    render(<Pagination aria-label="Results pages" {...owned} page={2} pageCount={5} onPageChange={() => {}} />);
    const nav = screen.getByRole('navigation', { name: 'Results pages' });
    expect(nav.hasAttribute('role')).toBe(false);
    expect(nav.hasAttribute('aria-labelledby')).toBe(false);
  });

  it('forwards ref, className and other attributes to the nav', () => {
    const ref = createRef<HTMLElement>();
    render(<Pagination ref={ref} aria-label="Results pages" className="extra" data-x="1" page={1} pageCount={3} onPageChange={() => {}} />);
    const nav = screen.getByRole('navigation');
    expect(ref.current).toBe(nav);
    expect(nav.classList.contains('ds-pagination')).toBe(true);
    expect(nav.classList.contains('extra')).toBe(true);
    expect(nav.getAttribute('data-x')).toBe('1');
  });
});

describe('Pagination current page and names', () => {
  it('marks exactly the current page with aria-current="page"', () => {
    render(<Pagination aria-label="Results pages" page={3} pageCount={5} onPageChange={() => {}} />);
    const current = document.querySelectorAll('[aria-current]');
    expect(current).toHaveLength(1);
    expect(current[0]?.getAttribute('aria-current')).toBe('page');
    expect(current[0]?.textContent).toBe('3');
    expectAccessibleName(screen.getByRole('button', { name: 'Page 3' }), 'Page 3');
  });

  it('names previous and next, and names each page with the number as its text', () => {
    render(<Pagination aria-label="Results pages" page={3} pageCount={5} onPageChange={() => {}} />);
    expectAccessibleName(screen.getByRole('button', { name: 'Previous page' }), 'Previous page');
    expectAccessibleName(screen.getByRole('button', { name: 'Next page' }), 'Next page');
    expect(screen.getByRole('button', { name: 'Page 4' }).textContent).toBe('4');
  });

  it('takes the labels from the caller (another language)', () => {
    render(<Pagination aria-label="Paginas" page={2} pageCount={3} previousLabel="Anterior" nextLabel="Siguiente" pageLabel={(n) => `Pagina ${n}`} onPageChange={() => {}} />);
    expect(screen.getByRole('button', { name: 'Anterior' })).toBeTruthy();
    expect(screen.getByRole('button', { name: 'Siguiente' })).toBeTruthy();
    expect(screen.getByRole('button', { name: 'Pagina 2' }).getAttribute('aria-current')).toBe('page');
  });
});

describe('Pagination ends and gaps', () => {
  it('disables previous on the first page and next on the last, as real disabled buttons (not focusable)', async () => {
    const user = userEvent.setup();
    const onPageChange = vi.fn();
    const { rerender } = render(<Pagination aria-label="Results pages" page={1} pageCount={3} onPageChange={onPageChange} />);
    const previous = screen.getByRole('button', { name: 'Previous page' });
    expect(previous.hasAttribute('disabled')).toBe(true);
    expect(screen.getByRole('button', { name: 'Next page' }).hasAttribute('disabled')).toBe(false);
    await user.click(previous);
    await user.tab();
    expect(document.activeElement).not.toBe(previous);
    rerender(<Pagination aria-label="Results pages" page={3} pageCount={3} onPageChange={onPageChange} />);
    expect(screen.getByRole('button', { name: 'Next page' }).hasAttribute('disabled')).toBe(true);
    expect(onPageChange).not.toHaveBeenCalled();
  });

  it('with one page, both ends are disabled', () => {
    render(<Pagination aria-label="Results pages" page={1} pageCount={1} onPageChange={() => {}} />);
    expect(screen.getByRole('button', { name: 'Previous page' }).hasAttribute('disabled')).toBe(true);
    expect(screen.getByRole('button', { name: 'Next page' }).hasAttribute('disabled')).toBe(true);
  });

  it('draws a gap as a hidden list item: not interactive, not announced, not in the list count', () => {
    render(<Pagination aria-label="Results pages" page={10} pageCount={20} onPageChange={() => {}} />);
    const gaps = document.querySelectorAll('.ds-pagination__gap');
    expect(gaps).toHaveLength(2);
    for (const gap of gaps) {
      expect(gap.getAttribute('aria-hidden')).toBe('true');
      expect(gap.querySelector('a, button')).toBeNull();
    }
    // previous, next and 5 pages (1, 9, 10, 11, 20) are the items a user meets: 7 controls
    expect(within(screen.getByRole('list')).getAllByRole('listitem')).toHaveLength(7);
    expect(within(screen.getByRole('navigation')).getAllByRole('button')).toHaveLength(7);
  });

  it('shows the numbers the window gives (page 10 of 20)', () => {
    render(<Pagination aria-label="Results pages" page={10} pageCount={20} onPageChange={() => {}} />);
    const pages = screen.getAllByRole('button', { name: /^Page / }).map((b) => b.textContent);
    expect(pages).toEqual(['1', '9', '10', '11', '20']);
  });
});

describe('Pagination as buttons', () => {
  it('calls onPageChange with the number of the page, previous and next', async () => {
    const user = userEvent.setup();
    const onPageChange = vi.fn();
    render(<Pagination aria-label="Results pages" page={3} pageCount={5} onPageChange={onPageChange} />);
    await user.click(screen.getByRole('button', { name: 'Page 5' }));
    await user.click(screen.getByRole('button', { name: 'Previous page' }));
    await user.click(screen.getByRole('button', { name: 'Next page' }));
    expect(onPageChange.mock.calls).toEqual([[5], [2], [4]]);
  });

  it('does not call onPageChange for the current page', async () => {
    const user = userEvent.setup();
    const onPageChange = vi.fn();
    render(<Pagination aria-label="Results pages" page={3} pageCount={5} onPageChange={onPageChange} />);
    await user.click(screen.getByRole('button', { name: 'Page 3' }));
    expect(onPageChange).not.toHaveBeenCalled();
  });

  it('is reachable and operable with the keyboard', async () => {
    const user = userEvent.setup();
    const onPageChange = vi.fn();
    render(<Pagination aria-label="Results pages" page={2} pageCount={3} onPageChange={onPageChange} />);
    await user.tab();
    expect(document.activeElement).toBe(screen.getByRole('button', { name: 'Previous page' }));
    await user.keyboard('{Enter}');
    expect(onPageChange).toHaveBeenCalledWith(1);
  });
});

describe('Pagination as links', () => {
  it('renders pages as links with the built address, and previous and next as links in the middle', () => {
    render(<Pagination aria-label="Article pages" page={3} pageCount={8} hrefForPage={(n) => `/p/${n}`} />);
    expect(screen.getByRole('link', { name: 'Page 4' }).getAttribute('href')).toBe('/p/4');
    expect(screen.getByRole('link', { name: 'Previous page' }).getAttribute('href')).toBe('/p/2');
    expect(screen.getByRole('link', { name: 'Next page' }).getAttribute('href')).toBe('/p/4');
    const current = screen.getByRole('link', { name: 'Page 3' });
    expect(current.getAttribute('aria-current')).toBe('page');
    expectAccessibleName(current, 'Page 3');
  });

  it('has no dead link at the ends: previous on the first page is a disabled button, not an anchor without href', () => {
    render(<Pagination aria-label="Article pages" page={1} pageCount={8} hrefForPage={(n) => `/p/${n}`} />);
    expect(screen.queryByRole('link', { name: 'Previous page' })).toBeNull();
    expect(screen.getByRole('button', { name: 'Previous page' }).hasAttribute('disabled')).toBe(true);
    for (const link of screen.getAllByRole('link')) expect(link.hasAttribute('href')).toBe(true);
  });
});

describe('Pagination validation (the component never throws)', () => {
  afterEach(() => vi.restoreAllMocks());
  const quiet = () => vi.spyOn(console, 'error').mockImplementation(() => {});

  it('renders nothing, and reports nothing, for pageCount 0 (an empty result set)', () => {
    const spy = quiet();
    const { container } = render(<Pagination aria-label="Results pages" page={1} pageCount={0} onPageChange={() => {}} />);
    expect(container.childElementCount).toBe(0);
    expect(spy).not.toHaveBeenCalled();
  });

  it.each([
    ['NaN count', 1, Number.NaN],
    ['fractional count', 1, 5.5],
    ['negative count', 1, -3],
    ['Infinity count', 1, Number.POSITIVE_INFINITY],
  ])('renders nothing and reports once for %s', (_name, page, pageCount) => {
    const spy = quiet();
    const { container } = render(<Pagination aria-label="Results pages" page={page} pageCount={pageCount} onPageChange={() => {}} />);
    expect(container.childElementCount).toBe(0);
    expect(spy).toHaveBeenCalledTimes(1);
  });

  it.each([
    ['page 0', 0, '1'],
    ['page past the end', 9, '5'],
    ['negative page', -2, '1'],
    ['NaN page', Number.NaN, '1'],
    ['fractional page', 2.5, '1'],
  ])('clamps %s to a real page, marks it current and reports once', (_name, page, current) => {
    const spy = quiet();
    render(<Pagination aria-label="Results pages" page={page} pageCount={5} onPageChange={() => {}} />);
    const marked = document.querySelectorAll('[aria-current="page"]');
    expect(marked).toHaveLength(1);
    expect(marked[0]?.textContent).toBe(current);
    expect(spy).toHaveBeenCalledTimes(1);
  });

  it('falls back to the default counts for a bad siblingCount or boundaryCount, and reports once', () => {
    const spy = quiet();
    render(<Pagination aria-label="Results pages" page={10} pageCount={20} siblingCount={-1} boundaryCount={Number.NaN} onPageChange={() => {}} />);
    expect(screen.getAllByRole('button', { name: /^Page / }).map((b) => b.textContent)).toEqual(['1', '9', '10', '11', '20']);
    expect(spy).toHaveBeenCalledTimes(1);
  });

  it('does not throw when pageCount goes 0 -> 5 -> 0 on a rerender (the hooks run on every render)', () => {
    quiet();
    const view = (count: number) => <Pagination aria-label="Results pages" page={1} pageCount={count} onPageChange={() => {}} />;
    const { rerender, container } = render(view(0));
    expect(container.childElementCount).toBe(0);
    expect(() => rerender(view(5))).not.toThrow();
    expect(screen.getByRole('navigation', { name: 'Results pages' })).toBeTruthy();
    expect(() => rerender(view(0))).not.toThrow();
    expect(container.childElementCount).toBe(0);
  });

  it('does not throw when pageCount goes invalid -> valid -> invalid', () => {
    quiet();
    const view = (count: number) => <Pagination aria-label="Results pages" page={1} pageCount={count} onPageChange={() => {}} />;
    const { rerender, container } = render(view(Number.NaN));
    expect(() => rerender(view(3))).not.toThrow();
    expect(screen.getByRole('navigation')).toBeTruthy();
    expect(() => rerender(view(-1))).not.toThrow();
    expect(container.childElementCount).toBe(0);
  });

  it('is silent for valid input', () => {
    const spy = quiet();
    render(<Pagination aria-label="Results pages" page={2} pageCount={5} onPageChange={() => {}} />);
    expect(spy).not.toHaveBeenCalled();
  });
});

describe('Pagination previous and next (WCAG 2.5.3 Label in Name)', () => {
  it('the arrow is a graphic with no text, so there is no visible text for the name to contradict', () => {
    render(<Pagination aria-label="Results pages" page={2} pageCount={5} onPageChange={() => undefined} />);
    for (const name of ['Previous page', 'Next page']) {
      const button = screen.getByRole('button', { name });
      expect(button.querySelector('svg[aria-hidden="true"]')).not.toBeNull();
      expect(button.textContent).toBe('');
    }
  });
});
