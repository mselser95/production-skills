import type { ComponentPropsWithRef } from 'react';
import { Textarea } from '../../src/index.ts';
import type { TextareaProps } from '../../src/index.ts';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// A textarea declares no callback of its own: these are the native ones a row passes a spy for.
export const callbacks = declareCallbacks<TextareaProps, ComponentPropsWithRef<'textarea'>>()(['onChange', 'onFocus', 'onBlur']);

// A caller may override none of the attributes the component owns (aria-invalid, aria-describedby).
export const overridable: Overridable = {};

// One row per interesting state of Textarea. The wrapper <div> gives the click probe something non-interactive to press.
export const rows: readonly Row[] = [
  {
    component: 'Textarea',
    state: 'default, with every callback a caller can pass',
    render: (spy) => (
      <div>
        <Textarea label="Email" onChange={spy('onChange')} onFocus={spy('onFocus')} onBlur={spy('onBlur')} />
      </div>
    ),
  },
  { component: 'Textarea', state: 'with a hint', render: (spy) => <Textarea label="Email" hint="We never share it" onChange={spy('onChange')} /> },
  { component: 'Textarea', state: 'with an error', render: (spy) => <Textarea label="Email" error="Enter a valid address" onChange={spy('onChange')} /> },
  { component: 'Textarea', state: 'invalid with no message', render: () => <Textarea label="Email" invalid /> },
  { component: 'Textarea', state: 'hint, error and a description of the caller', render: () => <div><p id="rules">Rules</p><Textarea label="Email" aria-describedby="rules" hint="Hint" error="Error" /></div> },
  { component: 'Textarea', state: 'required', render: () => <Textarea label="Name" required /> },
  { component: 'Textarea', state: 'disabled', render: () => <Textarea label="Name" disabled defaultValue="Ada" /> },
  { component: 'Textarea', state: 'read-only', render: () => <Textarea label="Name" readOnly defaultValue="Ada" /> },
  { component: 'Textarea', state: 'with a value, autocomplete and a caller id', render: () => <Textarea label="Email" id="email-field" autoComplete="email" defaultValue="ada@example.com" /> },
  { component: 'Textarea', state: 'several rows', render: () => <Textarea label="Notes" rows={6} /> },
  { component: 'Textarea', state: 'long content that scrolls', render: () => <Textarea label="Notes" rows={3} defaultValue={Array.from({ length: 40 }, (_, index) => `Line ${String(index + 1)} of a long note`).join('\n')} /> },
  { component: 'Textarea', state: 'a long unbroken word', render: () => <Textarea label="Notes" defaultValue={'x'.repeat(200)} /> },
  { component: 'Textarea', state: 'a long label and hint', render: () => <Textarea label="A label long enough that it has to wrap onto a second line in a narrow column" hint="A hint long enough that it also has to wrap onto a second line in a narrow column" /> },
  { component: 'Textarea', state: 'inside a form, next to plain text', render: () => <form><p>Account</p><Textarea label="Email" name="email" /></form> },
  {
    component: 'Textarea',
    state: 'a long unbroken word as a flex item of a narrow row (the wrapper is the item)',
    render: () => (
      <div style={{ display: 'flex', gap: '1rem', inlineSize: '16rem' }}>
        <Textarea label="Unbrokenlabelofanaccountholderthatcannotwrap" hint="Ahintwithoneunbrokenwordthatcannotwrapeither" defaultValue={'x'.repeat(200)} />
        <span>Next to it</span>
      </div>
    ),
  },
];
