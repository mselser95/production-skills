import type { ComponentPropsWithRef, ReactNode } from 'react';
import { cx } from '../../internal/cx.ts';
import { useReportOnce } from '../../internal/devReport.ts';
import { useUnnamedReport } from '../../internal/name.ts';
import { Button } from '../Button/Button.tsx';
import { Link } from '../Link/Link.tsx';
import './Pagination.css';

/** One entry of the window: a page number, or a gap that stands for the pages left out (`start` before the middle run, `end` after it). */
export type PaginationItem = number | 'start-ellipsis' | 'end-ellipsis';

/** A whole number (no NaN, no Infinity, no fraction). */
const integer = (value: unknown): value is number => typeof value === 'number' && Number.isInteger(value);

function range(from: number, to: number): number[] {
  return Array.from({ length: Math.max(to - from + 1, 0) }, (_, index) => from + index);
}

/**
 * Which items the control shows (APG "Pagination" pattern: first and last stay reachable, the current page keeps its neighbours).
 * `boundaryCount` pages sit at each end and `siblingCount` pages on each side of the current one; a gap of ONE page shows that page
 * instead of an ellipsis (the ellipsis would hide no more than the number does). Once `pageCount` exceeds the window, its length is constant.
 * Throws a `RangeError` for a `page` or `pageCount` that is not an integer, a `pageCount` below 1, a `page` outside 1..pageCount, or a negative or
 * non-integer count: the caller has a bug, and a clamped answer would hide it.
 */
export function paginationWindow(page: number, pageCount: number, siblingCount = 1, boundaryCount = 1): PaginationItem[] {
  if (!integer(pageCount) || pageCount < 1) throw new RangeError(`Pagination: pageCount must be an integer of at least 1, got ${String(pageCount)}`);
  if (!integer(page) || page < 1 || page > pageCount) throw new RangeError(`Pagination: page must be an integer from 1 to ${pageCount}, got ${String(page)}`);
  if (!integer(siblingCount) || siblingCount < 0) throw new RangeError(`Pagination: siblingCount must be an integer of at least 0, got ${String(siblingCount)}`);
  if (!integer(boundaryCount) || boundaryCount < 0) throw new RangeError(`Pagination: boundaryCount must be an integer of at least 0, got ${String(boundaryCount)}`);
  const start = range(1, Math.min(boundaryCount, pageCount));
  const end = range(Math.max(pageCount - boundaryCount + 1, boundaryCount + 1), pageCount);
  const siblingsStart = Math.max(Math.min(page - siblingCount, pageCount - boundaryCount - siblingCount * 2 - 1), boundaryCount + 2);
  const siblingsEnd = Math.min(Math.max(page + siblingCount, boundaryCount + siblingCount * 2 + 2), end[0] === undefined ? pageCount - 1 : end[0] - 2);
  const before: PaginationItem[] = siblingsStart > boundaryCount + 2 ? ['start-ellipsis'] : boundaryCount + 1 < pageCount - boundaryCount ? [boundaryCount + 1] : [];
  const after: PaginationItem[] = siblingsEnd < pageCount - boundaryCount - 1 ? ['end-ellipsis'] : pageCount - boundaryCount > boundaryCount ? [pageCount - boundaryCount] : [];
  return [...start, ...before, ...range(siblingsStart, siblingsEnd), ...after, ...end];
}

type PaginationBase = Omit<ComponentPropsWithRef<'nav'>, 'children' | 'role' | 'aria-label' | 'aria-labelledby'> & {
  /** The name of the landmark (`Results pages`). Required: a page can hold more than one navigation, and each needs a name that tells it apart. */
  'aria-label': string;
  /** The current page, from 1 to `pageCount`. */
  page: number;
  /** How many pages there are, at least 1. */
  pageCount: number;
  /** Pages on each side of the current one. Default 1. */
  siblingCount?: number;
  /** Pages kept at each end. Default 1. */
  boundaryCount?: number;
  /** The name of the previous control. Default `Previous page`. */
  previousLabel?: string;
  /** The name of the next control. Default `Next page`. */
  nextLabel?: string;
  /** The name of the control for one page (its text is the number). Default `Page 3`. The current page is announced by `aria-current`, not by the name. */
  pageLabel?: (page: number) => string;
};

/** Pages are links when the caller can build their addresses (navigation changes the URL), buttons when the caller handles the change. Exactly one of the two. */
type Mode = { hrefForPage: (page: number) => string; onPageChange?: undefined } | { onPageChange: (page: number) => void; hrefForPage?: undefined };
export type PaginationProps = PaginationBase & Mode;

const PREVIOUS = 'M6 1 1 6l5 5';
const NEXT = 'M2 1l5 5-5 5';

/** The previous / next arrow: a decorative graphic, not text, so the control has no visible text that its `aria-label` must contain (WCAG 2.5.3). It holds BOTH shapes and the stylesheet shows the one that fits the text direction (the character it replaced mirrored by itself). */
const chevron = (direction: 'previous' | 'next'): ReactNode => (
  <svg className="ds-pagination__chevron" viewBox="0 0 8 12" focusable="false" aria-hidden="true">
    <path className="ds-pagination__chevron-ltr" fill="none" stroke="currentColor" strokeWidth="1.5" d={direction === 'previous' ? PREVIOUS : NEXT} />
    <path className="ds-pagination__chevron-rtl" fill="none" stroke="currentColor" strokeWidth="1.5" d={direction === 'previous' ? NEXT : PREVIOUS} />
  </svg>
);

const defaultPageLabel = (page: number): string => `Page ${page}`;

/**
 * A `<nav>` landmark holding a list of page controls. The current page carries `aria-current="page"`. In links mode it is a self-link (a link to
 * its own address, which is accepted); in buttons mode it is a focusable button that does nothing (it does not call `onPageChange`). Previous and next
 * are real `Button`s that are `disabled` at the ends (not focusable), other pages are `Link`s with `hrefForPage` or `Button`s with `onPageChange`.
 * A gap is an `aria-hidden` list item: not focusable, not counted by the list, not announced.
 * `role`, `aria-labelledby` and `children` are owned. The component never throws for its numbers: `pageCount` 0 (an empty result set) renders nothing,
 * silently; any other invalid `pageCount` renders nothing and an invalid `page` is clamped into 1..pageCount (1 for NaN), an invalid `siblingCount` or
 * `boundaryCount` falls back to its default; each is reported ONCE in development (`useReportOnce`). `paginationWindow`, the pure function, throws.
 */
export function Pagination({
  page,
  pageCount,
  siblingCount = 1,
  boundaryCount = 1,
  previousLabel = 'Previous page',
  nextLabel = 'Next page',
  pageLabel = defaultPageLabel,
  hrefForPage,
  onPageChange,
  className,
  ref,
  ...rest
}: PaginationProps) {
  const countOk = integer(pageCount) && pageCount >= 1;
  const pageOk = countOk && integer(page) && page >= 1 && page <= pageCount;
  const siblingsOk = integer(siblingCount) && siblingCount >= 0;
  const boundaryOk = integer(boundaryCount) && boundaryCount >= 0;
  const problems = [
    !countOk && pageCount !== 0 ? `pageCount must be an integer of at least 1 (got ${String(pageCount)}); nothing is rendered` : undefined,
    countOk && !pageOk ? `page must be an integer from 1 to ${pageCount} (got ${String(page)}); it is clamped` : undefined,
    !siblingsOk ? `siblingCount must be an integer of at least 0 (got ${String(siblingCount)}); 1 is used` : undefined,
    !boundaryOk ? `boundaryCount must be an integer of at least 0 (got ${String(boundaryCount)}); 1 is used` : undefined,
  ].filter((text) => text !== undefined);
  useReportOnce(problems.length === 0 ? undefined : `Pagination: ${problems.join('; ')}`);
  useUnnamedReport('Pagination', { 'aria-label': rest['aria-label'] });
  // every hook is above this line: a return before one changes the hook count between renders
  if (!countOk) return null;
  const shown = pageOk ? page : integer(page) ? Math.min(Math.max(page, 1), pageCount) : 1;
  const items = paginationWindow(shown, pageCount, siblingsOk ? siblingCount : 1, boundaryOk ? boundaryCount : 1);
  const control = (target: number, label: string, text: ReactNode, current: boolean, variant: 'primary' | 'secondary', disabled: boolean) => {
    if (hrefForPage !== undefined && !disabled) {
      return (
        <Link className="ds-pagination__link" variant="standalone" href={hrefForPage(target)} aria-label={label} aria-current={current ? 'page' : undefined}>
          {text}
        </Link>
      );
    }
    return (
      <Button
        className="ds-pagination__button"
        variant={variant}
        aria-label={label}
        aria-current={current ? 'page' : undefined}
        disabled={disabled}
        onClick={() => {
          if (!current) onPageChange?.(target);
        }}
      >
        {text}
      </Button>
    );
  };
  return (
    <nav {...rest} ref={ref} role={undefined} aria-labelledby={undefined} className={cx('ds-pagination', className)}>
      <ul className="ds-pagination__list">
        <li className="ds-pagination__item">{control(shown - 1, previousLabel, chevron('previous'), false, 'secondary', shown === 1)}</li>
        {items.map((item) =>
          typeof item === 'number' ? (
            <li key={item} className="ds-pagination__item">
              {control(item, pageLabel(item), String(item), item === shown, item === shown ? 'primary' : 'secondary', false)}
            </li>
          ) : (
            <li key={item} className="ds-pagination__item ds-pagination__gap" aria-hidden="true">
              {'…'}
            </li>
          ),
        )}
        <li className="ds-pagination__item">{control(shown + 1, nextLabel, chevron('next'), false, 'secondary', shown === pageCount)}</li>
      </ul>
    </nav>
  );
}
