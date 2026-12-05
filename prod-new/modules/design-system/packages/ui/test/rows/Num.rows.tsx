import type { ComponentPropsWithRef } from 'react';
import { Num } from '../../src/components/Num/Num.tsx';
import type { NumProps } from '../../src/components/Num/Num.tsx';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// A number is not interactive and takes no callback of its own; the native data element declares none.
export const callbacks = declareCallbacks<NumProps, ComponentPropsWithRef<'data'>>()([]);

// The component writes no aria attribute, so a caller may override none.
export const overridable: Overridable = {};

export const rows: readonly Row[] = [
  { component: 'Num', state: 'decimal', render: () => <Num value={1234.5} locale="en-US" /> },
  { component: 'Num', state: 'currency', render: () => <Num value={1234.5} locale="de-DE" format="currency" currency="EUR" /> },
  { component: 'Num', state: 'percent, signed', render: () => <Num value={0.256} locale="en-US" format="percent" signDisplay="always" /> },
  { component: 'Num', state: 'unit', render: () => <Num value={12} locale="en-US" format="unit" unit="kilometer" /> },
  { component: 'Num', state: 'compact, with the full number in the title', render: () => <Num value={1234567} locale="en-US" notation="compact" /> },
  { component: 'Num', state: 'bigint', render: () => <Num value={12345678901234567890n} locale="en-US" /> },
];
