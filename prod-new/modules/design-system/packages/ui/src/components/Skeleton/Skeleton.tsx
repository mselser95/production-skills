import type { ComponentPropsWithRef } from 'react';
import { cx } from '../../internal/cx.ts';
import './Skeleton.css';

/** The three placeholder shapes: a line of text, a block, a round avatar-like disc. */
export const SKELETON_SHAPES = ['text', 'rectangle', 'circle'] as const;
export type SkeletonShape = (typeof SKELETON_SHAPES)[number];

/** `aria-hidden`, `role` and `tabIndex` are owned by the component and not props; a placeholder is never read and never focused. */
export type SkeletonProps = Omit<ComponentPropsWithRef<'span'>, 'children' | 'role' | 'tabIndex' | 'aria-hidden' | 'aria-live' | 'aria-busy' | 'aria-label' | 'aria-labelledby'> & {
  shape?: SkeletonShape;
};

/** What the component owns, written after the rest props so a caller's value cannot win. */
const OWNED = { role: undefined, tabIndex: undefined, 'aria-live': undefined, 'aria-busy': undefined, 'aria-label': undefined, 'aria-labelledby': undefined, 'aria-hidden': true } as const;

/**
 * A decorative loading placeholder: an empty `<span aria-hidden="true">`, never read and never focused. Design: DECORATIVE ONLY,
 * as Badge and Callout wrap no loading state; the region being loaded (a caller's own element) announces busy with `aria-busy="true"`
 * AND a status message (for example one with the ARIA status role and the text "Loading…", visually hidden if need be): aria-busy alone announces nothing in most screen readers, so the announcement lives in one place and a page of blocks is not read block by block.
 * The pulse switches off under prefers-reduced-motion.
 */
export function Skeleton({ shape = 'text', className, ref, ...rest }: SkeletonProps) {
  return <span {...rest} {...OWNED} ref={ref} className={cx('ds-skeleton', `ds-skeleton--${shape}`, className)} />;
}
