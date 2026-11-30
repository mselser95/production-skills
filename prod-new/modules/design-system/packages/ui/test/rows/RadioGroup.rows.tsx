import type { ComponentPropsWithRef } from 'react';
import { Radio, RadioGroup } from '../../src/index.ts';
import type { RadioGroupProps } from '../../src/index.ts';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// The group declares one callback of its own (onChange receives the option's change event, not the fieldset's); an option declares
// none of its own, and the native ones a row passes a spy for on an option (onFocus, onBlur) are listed here with it.
export const callbacks = declareCallbacks<RadioGroupProps, ComponentPropsWithRef<'fieldset'>>()(['onChange', 'onFocus', 'onBlur']);

// A caller may override none of the attributes the components own (role, aria-invalid, aria-describedby on the group; type on an option).
export const overridable: Overridable = {};

const PLANS = ['Free', 'Pro', 'Team'] as const;
const group = (props: Partial<RadioGroupProps>) => (
  <RadioGroup legend="Plan" {...props}>
    {PLANS.map((plan) => (
      <Radio key={plan} value={plan.toLowerCase()}>
        {plan}
      </Radio>
    ))}
  </RadioGroup>
);

export const rows: readonly Row[] = [
  {
    component: 'RadioGroup',
    state: 'unselected, with every callback a caller can pass',
    render: (spy) => (
      <div>
        <RadioGroup legend="Plan" onChange={spy('onChange')}>
          <Radio value="free" onChange={spy('onChange')} onFocus={spy('onFocus')} onBlur={spy('onBlur')}>
            Free
          </Radio>
          <Radio value="pro">Pro</Radio>
        </RadioGroup>
      </div>
    ),
  },
  { component: 'RadioGroup', state: 'one selected', render: () => group({ defaultValue: 'pro' }) },
  { component: 'RadioGroup', state: 'controlled', render: (spy) => group({ value: 'free', onChange: spy('onChange') }) },
  { component: 'RadioGroup', state: 'disabled group', render: () => group({ disabled: true, defaultValue: 'pro' }) },
  {
    component: 'RadioGroup',
    state: 'one disabled option',
    render: () => (
      <RadioGroup legend="Plan">
        <Radio value="free">Free</Radio>
        <Radio value="pro" disabled>
          Pro (sold out)
        </Radio>
        <Radio value="team">Team</Radio>
      </RadioGroup>
    ),
  },
  { component: 'RadioGroup', state: 'required', render: () => group({ required: true }) },
  { component: 'RadioGroup', state: 'with a hint', render: () => group({ hint: 'You can change it later' }) },
  { component: 'RadioGroup', state: 'with an error', render: () => group({ required: true, error: 'Pick a plan to continue' }) },
  { component: 'RadioGroup', state: 'hint, error and a description of the caller', render: () => <div><p id="rules">Rules</p>{group({ 'aria-describedby': 'rules', hint: 'Hint', error: 'Error' })}</div> },
  {
    component: 'RadioGroup',
    state: 'long labels that wrap',
    render: () => (
      <RadioGroup legend="Which statement describes the situation best, in as many words as it takes to wrap the legend on a narrow screen">
        <Radio value="a">I would like to receive the weekly summary of everything that happened in the workspace, grouped by project and by person</Radio>
        <Radio value="b">Antidisestablishmentarianismpneumonoultramicroscopicsilicovolcanoconiosisfloccinaucinihilipilification</Radio>
      </RadioGroup>
    ),
  },
  {
    component: 'RadioGroup',
    state: 'many options',
    render: () => (
      <RadioGroup legend="Country" defaultValue="c3">
        {Array.from({ length: 12 }, (_, i) => (
          <Radio key={i} value={`c${String(i)}`}>
            {`Option number ${String(i)}`}
          </Radio>
        ))}
      </RadioGroup>
    ),
  },
  { component: 'RadioGroup', state: 'inline', render: () => group({ orientation: 'inline', defaultValue: 'free' }) },
  { component: 'RadioGroup', state: 'inline with long labels, wrapping', render: () => <RadioGroup legend="Plan" orientation="inline">{Array.from({ length: 6 }, (_, i) => <Radio key={i} value={`p${String(i)}`}>{`A plan with a rather long name ${String(i)}`}</Radio>)}</RadioGroup> },
  { component: 'RadioGroup', state: 'inside a form, with its own name', render: () => <form><p>Billing</p>{group({ name: 'plan' })}</form> },
  { component: 'Radio', state: 'default, with every callback a caller can pass', render: (spy) => <RadioGroup legend="Plan"><Radio value="free" onChange={spy('onChange')} onFocus={spy('onFocus')} onBlur={spy('onBlur')}>Free</Radio></RadioGroup> },
  { component: 'Radio', state: 'selected and disabled', render: () => <RadioGroup legend="Plan" defaultValue="free"><Radio value="free" disabled>Free</Radio><Radio value="pro">Pro</Radio></RadioGroup> },
  { component: 'Radio', state: 'no visible label, named by aria-label', render: () => <RadioGroup legend="Rows"><Radio value="r3" aria-label="Select row 3" /></RadioGroup> },
];
