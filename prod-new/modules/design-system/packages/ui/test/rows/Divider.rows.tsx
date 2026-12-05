import type { ComponentPropsWithRef } from 'react';
import { Divider } from '../../src/components/Divider/Divider.tsx';
import type { DividerProps } from '../../src/components/Divider/Divider.tsx';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// A divider is static and takes no callback of its own; the native hr declares none.
export const callbacks = declareCallbacks<DividerProps, ComponentPropsWithRef<'hr'>>()([]);

// The component owns role, aria-orientation, aria-hidden and tabIndex, so a caller may override none.
export const overridable: Overridable = {};

export const rows: readonly Row[] = [
  { component: 'Divider', state: 'horizontal (default)', render: () => <div><p>Above</p><Divider /><p>Below</p></div> },
  { component: 'Divider', state: 'horizontal, spacing sm', render: () => <div><p>Above</p><Divider spacing="sm" /><p>Below</p></div> },
  { component: 'Divider', state: 'horizontal, spacing md', render: () => <div><p>Above</p><Divider spacing="md" /><p>Below</p></div> },
  { component: 'Divider', state: 'horizontal, spacing lg', render: () => <div><p>Above</p><Divider spacing="lg" /><p>Below</p></div> },
  { component: 'Divider', state: 'vertical', render: () => <div style={{ display: 'flex', blockSize: '2rem' }}><span>Left</span><Divider orientation="vertical" spacing="md" /><span>Right</span></div> },
  { component: 'Divider', state: 'decorative horizontal', render: () => <div><p>Above</p><Divider decorative spacing="md" /><p>Below</p></div> },
  { component: 'Divider', state: 'decorative vertical', render: () => <div style={{ display: 'flex', blockSize: '2rem' }}><span>Left</span><Divider decorative orientation="vertical" spacing="md" /><span>Right</span></div> },
  { component: 'Divider', state: 'with a caller class', render: () => <div><p>Above</p><Divider className="extra" /><p>Below</p></div> },
];
