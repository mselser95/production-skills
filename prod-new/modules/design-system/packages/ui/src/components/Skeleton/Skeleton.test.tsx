// provenance: candidate; ttl: 2027-06-30; subject: Skeleton is a decorative aria-hidden span, one class per shape, owning role/tabindex/aria; the pulse switches off under prefers-reduced-motion
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { render, screen } from '@testing-library/react';
import { createRef } from 'react';
import { describe, expect, it, vi } from 'vitest';
import { SKELETON_SHAPES, Skeleton } from './Skeleton.tsx';

const probe = (props: Record<string, unknown> = {}): Element | null => {
  const { container } = render(<Skeleton {...props} />);
  return container.firstElementChild;
};

describe('Skeleton element', () => {
  it('is an empty <span> hidden from assistive technology, with no role and no accessible name', () => {
    const el = probe();
    expect(el?.tagName).toBe('SPAN');
    expect(el?.getAttribute('aria-hidden')).toBe('true');
    expect(el?.hasAttribute('role')).toBe(false);
    expect(el?.textContent).toBe('');
    expect(screen.queryByRole('progressbar')).toBeNull();
    expect(screen.queryByRole('status')).toBeNull();
  });

  it('owns aria-hidden, role, tabindex and the aria name/live attributes: values passed through a cast are dropped', () => {
    const el = probe({ 'aria-hidden': 'false', role: 'status', tabIndex: 0, 'aria-live': 'polite', 'aria-busy': 'true', 'aria-label': 'x' });
    expect(el?.getAttribute('aria-hidden')).toBe('true');
    for (const a of ['role', 'tabindex', 'aria-live', 'aria-busy', 'aria-label']) expect(el?.hasAttribute(a)).toBe(false);
  });

  it('forwards ref and passes native attributes to the span', () => {
    const objectRef = createRef<HTMLSpanElement>();
    const callback = vi.fn();
    const { container } = render(<Skeleton ref={objectRef} id="s1" data-probe="yes" />);
    expect(objectRef.current).toBe(container.firstElementChild);
    expect(container.firstElementChild?.getAttribute('id')).toBe('s1');
    expect(container.firstElementChild?.getAttribute('data-probe')).toBe('yes');
    render(<Skeleton ref={callback} />);
    expect(callback).toHaveBeenCalledTimes(1);
  });

  it('writes no inline style, whatever the shape', () => {
    for (const shape of SKELETON_SHAPES) {
      const { unmount } = render(<Skeleton shape={shape} />);
      expect(document.querySelectorAll('[style]')).toHaveLength(0);
      unmount();
    }
  });
});

describe('Skeleton shapes', () => {
  it('is ds-skeleton, ds-skeleton--<shape>, then a caller class; the default shape is text', () => {
    expect(SKELETON_SHAPES).toEqual(['text', 'rectangle', 'circle']);
    expect(probe()?.className).toBe('ds-skeleton ds-skeleton--text');
    const table = SKELETON_SHAPES.map((shape) => {
      const { container, unmount } = render(<Skeleton shape={shape} className="extra" />);
      const name = container.firstElementChild?.className;
      unmount();
      return name;
    });
    expect(table).toEqual(['ds-skeleton ds-skeleton--text extra', 'ds-skeleton ds-skeleton--rectangle extra', 'ds-skeleton ds-skeleton--circle extra']);
  });

  it('pulses, and the pulse is switched off under prefers-reduced-motion for the same selector', () => {
    const css = readFileSync(join(process.cwd(), 'src', 'components', 'Skeleton', 'Skeleton.css'), 'utf8');
    expect(css).toMatch(/animation:\s*ds-skeleton-pulse/);
    expect(css).toMatch(/@media \(prefers-reduced-motion: reduce\)\s*\{\s*\.ds-skeleton\s*\{\s*animation:\s*none/);
  });
});
