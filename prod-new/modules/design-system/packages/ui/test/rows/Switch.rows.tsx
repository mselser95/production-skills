import type { ComponentPropsWithRef } from 'react';
import { Switch } from '../../src/index.ts';
import type { SwitchProps } from '../../src/index.ts';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// A switch declares no callback of its own: these are the native ones a row passes a spy for.
export const callbacks = declareCallbacks<SwitchProps, ComponentPropsWithRef<'input'>>()(['onChange', 'onFocus', 'onBlur']);

// A caller may override none of the attributes the component owns (type, role).
export const overridable: Overridable = {};

export const rows: readonly Row[] = [
  {
    component: 'Switch',
    state: 'off, with every callback a caller can pass',
    render: (spy) => (
      <div>
        <Switch onChange={spy('onChange')} onFocus={spy('onFocus')} onBlur={spy('onBlur')}>
          Notifications
        </Switch>
      </div>
    ),
  },
  { component: 'Switch', state: 'on', render: (spy) => <Switch defaultChecked onChange={spy('onChange')}>Notifications</Switch> },
  { component: 'Switch', state: 'disabled', render: () => <Switch disabled>Notifications</Switch> },
  { component: 'Switch', state: 'disabled and on', render: () => <Switch disabled defaultChecked>Notifications</Switch> },
  { component: 'Switch', state: 'no visible label, named by aria-label', render: () => <Switch aria-label="Dark mode" /> },
];
