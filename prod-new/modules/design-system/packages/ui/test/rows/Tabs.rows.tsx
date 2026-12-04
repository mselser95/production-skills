import type { ComponentPropsWithRef } from 'react';
import { Tabs } from '../../src/components/Tabs/Tabs.tsx';
import type { TabItem, TabsProps } from '../../src/components/Tabs/Tabs.tsx';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// The one callback Tabs declares itself: onValueChange takes the new value, and the native div has no such prop. onKeyDown is the
// native one a row passes a spy for (it lands on the tablist).
export const callbacks = declareCallbacks<TabsProps, ComponentPropsWithRef<'div'>>()(['onValueChange', 'onKeyDown']);

// A caller may override none of the attributes the component owns (role and aria-orientation on the tablist).
export const overridable: Overridable = {};

const TABS = [
  { value: 'overview', label: 'Overview', panel: 'The overview.' },
  { value: 'usage', label: 'Usage', panel: 'How it is used.' },
  { value: 'billing', label: 'Billing', panel: 'What it costs.' },
] as const;
type Extra = Partial<Omit<TabsProps, 'tabs' | 'aria-label' | 'aria-labelledby'>> & { tabs?: readonly TabItem[] };
const tabs = (props: Extra) => <Tabs aria-label="Sections" tabs={TABS} {...props} />;

export const rows: readonly Row[] = [
  { component: 'Tabs', state: 'first tab selected, with every callback a caller can pass', render: (spy) => tabs({ onValueChange: spy('onValueChange'), onKeyDown: spy('onKeyDown') }) },
  { component: 'Tabs', state: 'a later tab selected', render: () => tabs({ defaultValue: 'usage' }) },
  { component: 'Tabs', state: 'controlled', render: (spy) => tabs({ value: 'billing', onValueChange: spy('onValueChange') }) },
  { component: 'Tabs', state: 'manual activation', render: () => tabs({ activation: 'manual' }) },
  { component: 'Tabs', state: 'vertical', render: () => tabs({ orientation: 'vertical', defaultValue: 'usage' }) },
  {
    component: 'Tabs',
    state: 'one disabled tab',
    render: () => <Tabs aria-label="Sections" tabs={[TABS[0], { ...TABS[1], disabled: true }, TABS[2]]} />,
  },
  {
    component: 'Tabs',
    state: 'named by a visible heading',
    render: () => (
      <div>
        <h2 id="tabs-heading">Account</h2>
        <Tabs aria-labelledby="tabs-heading" tabs={TABS} />
      </div>
    ),
  },
  {
    component: 'Tabs',
    state: 'long labels and panel text that wrap',
    render: () => (
      <Tabs
        aria-label="Sections"
        tabs={[
          { value: 'a', label: 'A tab with a rather long label that will not fit on one line of a narrow screen', panel: 'Antidisestablishmentarianismpneumonoultramicroscopicsilicovolcanoconiosisfloccinaucinihilipilification' },
          { value: 'b', label: 'Another', panel: 'Short.' },
        ]}
      />
    ),
  },
  {
    component: 'Tabs',
    state: 'many tabs',
    render: () => <Tabs aria-label="Months" tabs={Array.from({ length: 12 }, (_, i) => ({ value: `m${String(i)}`, label: `Month ${String(i + 1)}`, panel: `Panel ${String(i + 1)}` }))} />,
  },
];
