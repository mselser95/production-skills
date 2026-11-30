import type { ComponentPropsWithRef } from 'react';
import { Select } from '../../src/index.ts';
import type { SelectProps } from '../../src/index.ts';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// A select declares no callback of its own: these are the native ones a row passes a spy for.
export const callbacks = declareCallbacks<SelectProps, ComponentPropsWithRef<'select'>>()(['onChange', 'onFocus', 'onBlur']);

// A caller may override none of the attributes the component owns (role, aria-invalid, aria-describedby, multiple, size).
export const overridable: Overridable = {};

const fruit = [
  <option key="apple" value="apple">Apple</option>,
  <option key="pear" value="pear">Pear</option>,
  <option key="plum" value="plum">Plum</option>,
];

// One row per interesting state of Select. The wrapper <div> gives the click probe something non-interactive to press.
export const rows: readonly Row[] = [
  {
    component: 'Select',
    state: 'default with a selected value, with every callback a caller can pass',
    render: (spy) => (
      <div>
        <Select label="Fruit" defaultValue="pear" onChange={spy('onChange')} onFocus={spy('onFocus')} onBlur={spy('onBlur')}>{fruit}</Select>
      </div>
    ),
  },
  { component: 'Select', state: 'placeholder shown', render: (spy) => <Select label="Fruit" placeholder="Choose a fruit" onChange={spy('onChange')}>{fruit}</Select> },
  { component: 'Select', state: 'required, on the placeholder', render: () => <Select label="Fruit" required placeholder="Choose a fruit">{fruit}</Select> },
  { component: 'Select', state: 'with a hint', render: () => <Select label="Fruit" hint="Pick the one you like most" defaultValue="apple">{fruit}</Select> },
  { component: 'Select', state: 'with an error', render: () => <Select label="Fruit" placeholder="Choose a fruit" error="Choose a fruit to continue">{fruit}</Select> },
  { component: 'Select', state: 'invalid with no message', render: () => <Select label="Fruit" invalid defaultValue="apple">{fruit}</Select> },
  { component: 'Select', state: 'hint, error and a description of the caller', render: () => <div><p id="rules">Rules</p><Select label="Fruit" aria-describedby="rules" hint="Hint" error="Error">{fruit}</Select></div> },
  { component: 'Select', state: 'disabled', render: () => <Select label="Fruit" disabled defaultValue="pear">{fruit}</Select> },
  {
    component: 'Select',
    state: 'a long option label that the closed control must contain',
    render: () => (
      <div>
        <Select label="Plan" defaultValue="long">
          <option value="short">Short</option>
          <option value="long">An option label long enough that the closed control has to cut it short inside a narrow column, and it must not overflow its container</option>
        </Select>
      </div>
    ),
  },
  {
    component: 'Select',
    state: 'option groups',
    render: () => (
      <Select label="Food" defaultValue="leek">
        <optgroup label="Fruit">
          <option value="apple">Apple</option>
          <option value="pear">Pear</option>
        </optgroup>
        <optgroup label="Vegetables">
          <option value="leek">Leek</option>
          <option value="kale" disabled>Kale (out of season)</option>
        </optgroup>
      </Select>
    ),
  },
  {
    component: 'Select',
    state: 'many options',
    render: () => (
      <Select label="Number" defaultValue="n12">
        {Array.from({ length: 60 }, (_, index) => <option key={index} value={`n${String(index)}`}>{`Option number ${String(index + 1)}`}</option>)}
      </Select>
    ),
  },
  { component: 'Select', state: 'a long label and hint', render: () => <Select label="A label long enough that it has to wrap onto a second line in a narrow column" hint="A hint long enough that it also has to wrap onto a second line in a narrow column">{fruit}</Select> },
  { component: 'Select', state: 'inside a form, next to plain text', render: () => <form><p>Account</p><Select label="Fruit" name="fruit">{fruit}</Select></form> },
  {
    component: 'Select',
    state: 'a long option label as a flex item of a narrow row (the wrapper is the item)',
    render: () => (
      <div style={{ display: 'flex', gap: '1rem', inlineSize: '16rem' }}>
        <Select label="Unbrokenlabelofanaccountholderthatcannotwrap" hint="Ahintwithoneunbrokenwordthatcannotwrapeither" defaultValue="long">
          <option value="long">An option label long enough that the closed control has to cut it short, and the field must not push the row wider than its container</option>
        </Select>
        <span>Next to it</span>
      </div>
    ),
  },
];
