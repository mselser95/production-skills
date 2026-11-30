import type { ComponentPropsWithRef } from 'react';
import { INPUT_TYPES, Input } from '../../src/index.ts';
import type { InputProps } from '../../src/index.ts';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// An input declares no callback of its own: these are the native ones a row passes a spy for.
export const callbacks = declareCallbacks<InputProps, ComponentPropsWithRef<'input'>>()(['onChange', 'onFocus', 'onBlur']);

// A caller may override none of the attributes the component owns (type, aria-invalid, aria-describedby).
export const overridable: Overridable = {};

// One row per interesting state of Input. The wrapper <div> gives the click probe something non-interactive to press.
export const rows: readonly Row[] = [
  {
    component: 'Input',
    state: 'default, with every callback a caller can pass',
    render: (spy) => (
      <div>
        <Input label="Email" onChange={spy('onChange')} onFocus={spy('onFocus')} onBlur={spy('onBlur')} />
      </div>
    ),
  },
  { component: 'Input', state: 'with a hint', render: (spy) => <Input label="Email" hint="We never share it" onChange={spy('onChange')} /> },
  { component: 'Input', state: 'with an error', render: (spy) => <Input label="Email" error="Enter a valid address" onChange={spy('onChange')} /> },
  { component: 'Input', state: 'invalid with no message', render: () => <Input label="Email" invalid /> },
  { component: 'Input', state: 'hint, error and a description of the caller', render: () => <div><p id="rules">Rules</p><Input label="Email" aria-describedby="rules" hint="Hint" error="Error" /></div> },
  { component: 'Input', state: 'required', render: () => <Input label="Name" required /> },
  { component: 'Input', state: 'disabled', render: () => <Input label="Name" disabled defaultValue="Ada" /> },
  { component: 'Input', state: 'read-only', render: () => <Input label="Name" readOnly defaultValue="Ada" /> },
  { component: 'Input', state: 'with a value, autocomplete and a caller id', render: () => <Input label="Email" id="email-field" autoComplete="email" defaultValue="ada@example.com" /> },
  { component: 'Input', state: 'each allowed type', render: () => <div>{INPUT_TYPES.map((type) => <Input key={type} label={`Field ${type}`} type={type} />)}</div> },
  { component: 'Input', state: 'inside a form, next to plain text', render: () => <form><p>Account</p><Input label="Email" name="email" /></form> },
  {
    component: 'Input',
    state: 'a long value as a flex item of a narrow row (the wrapper is the item)',
    render: () => (
      <div style={{ display: 'flex', gap: '1rem', inlineSize: '16rem' }}>
        <Input label="Unbrokenlabelofanaccountholderthatcannotwrap" hint="Ahintwithoneunbrokenwordthatcannotwrapeither" data-scrollable defaultValue={'x'.repeat(120)} />
        <span>Next to it</span>
      </div>
    ),
  },
];
