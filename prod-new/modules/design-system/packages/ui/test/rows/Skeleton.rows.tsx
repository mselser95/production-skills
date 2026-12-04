import type { ComponentPropsWithRef } from 'react';
import { SKELETON_SHAPES, Skeleton } from '../../src/components/Skeleton/Skeleton.tsx';
import type { SkeletonProps } from '../../src/components/Skeleton/Skeleton.tsx';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// A skeleton is decorative and takes no callback in any row; the native span declares none of its own.
export const callbacks = declareCallbacks<SkeletonProps, ComponentPropsWithRef<'span'>>()([]);

// A caller may override none of the attributes the component owns (aria-hidden, role, tabindex, aria name and live attributes).
export const overridable: Overridable = {};

export const rows: readonly Row[] = [
  ...SKELETON_SHAPES.map((shape): Row => ({ component: 'Skeleton', state: `shape ${shape}`, render: () => <Skeleton shape={shape} /> })),
  { component: 'Skeleton', state: 'inside a busy region, with a caller class', render: () => <div aria-busy="true"><span role="status">Loading…</span><Skeleton className="extra" /></div> },
];
