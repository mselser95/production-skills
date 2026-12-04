// provenance: candidate; ttl: 2027-06-30; subject: the README sections of Skeleton, Pagination and EmptyState state what the code does (Pagination never throws for its numbers, only paginationWindow does; each "not props" row lists exactly the keys the props type omits; the dropped attributes are dropped); the four parts every section has are checked in test/components-readme.test.ts
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { render } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import { EmptyState, Pagination, Skeleton, paginationWindow } from '../src/index.ts';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const readme = readFileSync(join(root, 'README.md'), 'utf8').replace(/```[\s\S]*?```/g, '');

function section(name: string): string {
  const m = new RegExp(`^## ${name}\\n([\\s\\S]*?)(?=^## |$(?![\\s\\S]))`, 'm').exec(readme);
  return m?.[1] ?? '';
}

/** The keys of the README row whose second cell is `not props`. */
function notProps(name: string): string[] {
  const row = section(name).split('\n').find((line) => /\|\s*not props\s*\|/.test(line)) ?? '';
  const first = row.split(/(?<!\\)\|/)[1] ?? '';
  return [...first.matchAll(/`([^`]+)`/g)].map((m) => m[1] ?? '').sort();
}

/** The string keys the component's props type removes with `Omit<..., 'a' | 'b'>`, read from its source. */
function omitted(name: string, typeName: string): string[] {
  const src = readFileSync(join(root, 'src', 'components', name, `${name}.tsx`), 'utf8');
  const decl = new RegExp(`type ${typeName}\\s*=\\s*Omit<[^,]+,\\s*([^>]+)>`).exec(src)?.[1] ?? '';
  return [...decl.matchAll(/'([^']+)'/g)].map((m) => m[1] ?? '').sort();
}

describe('README: Pagination says what the component does with bad numbers', () => {
  const text = section('Pagination').replace(/\s+/g, ' ');

  it('says the component never throws, and that only paginationWindow does', () => {
    expect(text).toContain('The component never throws for its numbers');
    expect(text).toContain('Only the exported pure function `paginationWindow`');
    expect(text, 'the old claim that an invalid prop throws').not.toMatch(/invalid `page`, `pageCount` or count throws/);
  });

  it('is true: bad numbers render without a throw, and paginationWindow throws a RangeError', () => {
    const quiet = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    try {
      const bad: Array<Record<string, unknown>> = [
        { page: 1, pageCount: 0 },
        { page: 1, pageCount: -3 },
        { page: 1, pageCount: Number.NaN },
        { page: Number.NaN, pageCount: 5 },
        { page: 9, pageCount: 5 },
        { page: 2, pageCount: 5, siblingCount: -1, boundaryCount: 1.5 },
      ];
      for (const props of bad) {
        expect(() => render(<Pagination aria-label="Pages" onPageChange={() => undefined} {...(props as { page: number; pageCount: number })} />), JSON.stringify(props)).not.toThrow();
      }
      expect(() => paginationWindow(1, 0)).toThrow(RangeError);
    } finally {
      quiet.mockRestore();
    }
  });

  it('is true: pageCount 0 renders nothing and reports nothing; another invalid pageCount renders nothing and reports; an invalid page is clamped', () => {
    const quiet = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    try {
      const zero = render(<Pagination aria-label="Pages" onPageChange={() => undefined} page={1} pageCount={0} />);
      expect(zero.container.innerHTML).toBe('');
      expect(quiet).not.toHaveBeenCalled();
      const bad = render(<Pagination aria-label="Pages" onPageChange={() => undefined} page={1} pageCount={-3} />);
      expect(bad.container.innerHTML).toBe('');
      expect(quiet).toHaveBeenCalledTimes(1);
      const clamped = render(<Pagination aria-label="Pages" onPageChange={() => undefined} page={Number.NaN} pageCount={5} />);
      expect(clamped.container.querySelector('[aria-current="page"]')?.textContent).toBe('1');
    } finally {
      quiet.mockRestore();
    }
  });
});

/** Both lists must be non-empty: an empty pair would be equal and prove nothing (a broken regex or a removed row reads as "no keys"). */
function sameKeys(name: string, typeName: string, put: string[] = []): void {
  const inReadme = notProps(name);
  const inType = omitted(name, typeName).filter((k) => !put.includes(k));
  expect(inReadme.length, `${name}: the README "not props" row was not found or lists nothing`).toBeGreaterThan(0);
  expect(inType.length, `${name}: no omitted key was read from ${typeName}`).toBeGreaterThan(0);
  expect(inReadme).toEqual(inType);
}

describe('README: each "not props" row lists exactly the keys the props type omits', () => {
  it('Skeleton', () => {
    sameKeys('Skeleton', 'SkeletonProps');
  });

  it('Pagination (aria-label is omitted from the base and put back as a required prop, so it is a prop)', () => {
    sameKeys('Pagination', 'PaginationBase', ['aria-label']);
  });

  it('EmptyState', () => {
    sameKeys('EmptyState', 'EmptyStateProps');
  });
});

describe('README: Pagination fallbacks, seen in the rendered output', () => {
  const nav = (props: Record<string, unknown>) =>
    render(<Pagination aria-label="Pages" onPageChange={() => undefined} {...({ page: 1, pageCount: 5, ...props } as { page: number; pageCount: number })} />).container;
  const current = (c: HTMLElement) => c.querySelector('[aria-current="page"]')?.textContent;

  it('a whole page outside the range is clamped, any non-integer page is shown as 1, and the text says so', () => {
    const quiet = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    try {
      expect(current(nav({ page: 9 }))).toBe('5');
      expect(current(nav({ page: 0 }))).toBe('1');
      expect(current(nav({ page: 4.5 }))).toBe('1');
      expect(current(nav({ page: Number.NaN }))).toBe('1');
    } finally {
      quiet.mockRestore();
    }
    const text = section('Pagination').replace(/\s+/g, ' ');
    expect(text).toContain('any non-integer `page` (`2.5`, `NaN`) is shown as 1');
  });

  it('an invalid siblingCount or boundaryCount renders exactly as 1 would', () => {
    const quiet = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    try {
      const want = nav({ page: 10, pageCount: 20, siblingCount: 1, boundaryCount: 1 }).textContent;
      expect(want).toContain('10');
      expect(nav({ page: 10, pageCount: 20, siblingCount: -1 }).textContent).toBe(want);
      expect(nav({ page: 10, pageCount: 20, boundaryCount: 2.5 }).textContent).toBe(want);
    } finally {
      quiet.mockRestore();
    }
    expect(section('Pagination').replace(/\s+/g, ' ')).toContain('falls back to 1');
  });

  it('a caller\'s children are dropped', () => {
    const c = nav({ children: <li>caller-child</li> });
    expect(c.textContent).not.toContain('caller-child');
    expect(c.querySelector('[aria-current="page"]')).not.toBeNull();
  });
});

describe('README: the attributes the components own are dropped', () => {
  it('EmptyState writes no role and no aria-label even when a cast passes them', () => {
    const { container } = render(<EmptyState heading="None" headingLevel={2} {...({ role: 'alert', 'aria-label': 'x' } as object)} />);
    const root = container.firstElementChild;
    expect(root?.hasAttribute('role')).toBe(false);
    expect(root?.hasAttribute('aria-label')).toBe(false);
  });

  it('Skeleton stays aria-hidden and drops role, tabindex, aria-live, aria-busy and aria-label', () => {
    const { container } = render(<Skeleton {...({ role: 'img', tabIndex: 0, 'aria-live': 'polite', 'aria-busy': true, 'aria-label': 'x', 'aria-hidden': false } as object)} />);
    const el = container.firstElementChild;
    expect(el?.getAttribute('aria-hidden')).toBe('true');
    for (const attr of ['role', 'tabindex', 'aria-live', 'aria-busy', 'aria-label']) expect(el?.hasAttribute(attr), attr).toBe(false);
  });

  it('Skeleton prose describes ONE status message', () => {
    const text = section('Skeleton').replace(/\s+/g, ' ');
    expect(text).toContain('ONE status message');
    expect(text).not.toContain('visually hidden `Loading…` label');
  });
});
