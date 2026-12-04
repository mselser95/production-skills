import type { ComponentPropsWithRef } from 'react';
import { Progress } from '../../src/index.ts';
import type { ProgressProps } from '../../src/index.ts';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// A progress bar is not interactive and takes no callback in any row; the native progress declares none of its own.
export const callbacks = declareCallbacks<ProgressProps, ComponentPropsWithRef<'progress'>>()([]);

// A caller may override none of the attributes the component owns (role, value and max are read, the aria-value* are native).
export const overridable: Overridable = {};

export const rows: readonly Row[] = [
  { component: 'Progress', state: 'determinate, 30 of 100', render: () => <Progress aria-label="Upload" value={30} /> },
  { component: 'Progress', state: 'empty (0)', render: () => <Progress aria-label="Upload" value={0} /> },
  { component: 'Progress', state: 'complete (max)', render: () => <Progress aria-label="Upload" value={100} /> },
  { component: 'Progress', state: 'custom max with value text', render: () => <Progress aria-label="Files" value={3} max={10} aria-valuetext="3 of 10 files" /> },
  { component: 'Progress', state: 'out of range value is clamped', render: () => <Progress aria-label="Upload" value={250} /> },
  { component: 'Progress', state: 'indeterminate', render: () => <Progress aria-label="Loading" /> },
  { component: 'Progress', state: 'named by a visible label', render: () => <div><p id="p-label">Syncing photos</p><Progress aria-labelledby="p-label" value={60} /></div> },
  { component: 'Progress', state: 'in a narrow container, with a caller class', render: () => <div style={{ maxInlineSize: '12rem' }}><Progress className="extra" aria-label="Upload" value={45} /></div> },
];
