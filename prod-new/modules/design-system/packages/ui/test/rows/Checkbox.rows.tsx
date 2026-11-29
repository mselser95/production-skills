import type { ComponentPropsWithRef } from 'react';
import { Checkbox } from '../../src/index.ts';
import type { CheckboxProps } from '../../src/index.ts';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// A checkbox declares no callback of its own: these are the native ones a row passes a spy for.
export const callbacks = declareCallbacks<CheckboxProps, ComponentPropsWithRef<'input'>>()(['onChange', 'onFocus', 'onBlur']);

// A caller may override none of the attributes the component owns (type).
export const overridable: Overridable = {};

export const rows: readonly Row[] = [
  {
    component: 'Checkbox',
    state: 'default, with every callback a caller can pass',
    render: (spy) => (
      <div>
        <Checkbox onChange={spy('onChange')} onFocus={spy('onFocus')} onBlur={spy('onBlur')}>
          Accept terms
        </Checkbox>
      </div>
    ),
  },
  { component: 'Checkbox', state: 'checked', render: (spy) => <Checkbox defaultChecked onChange={spy('onChange')}>Accept terms</Checkbox> },
  { component: 'Checkbox', state: 'indeterminate', render: () => <Checkbox indeterminate>Select all</Checkbox> },
  { component: 'Checkbox', state: 'disabled', render: () => <Checkbox disabled>Accept terms</Checkbox> },
  { component: 'Checkbox', state: 'required', render: () => <Checkbox required>Accept terms</Checkbox> },
  { component: 'Checkbox', state: 'no visible label, named by aria-label', render: () => <Checkbox aria-label="Select row 3" /> },
  {
    component: 'Checkbox',
    state: 'a group in a fieldset with a legend',
    render: () => (
      <fieldset>
        <legend>Notify me about</legend>
        <Checkbox>Replies</Checkbox>
        <Checkbox>Mentions</Checkbox>
        <Checkbox>Releases</Checkbox>
      </fieldset>
    ),
  },
];
