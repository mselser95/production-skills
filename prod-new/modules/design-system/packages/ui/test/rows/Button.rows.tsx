import type { ComponentPropsWithRef } from 'react';
import { Button } from '../../src/index.ts';
import type { ButtonProps } from '../../src/index.ts';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// Every callback prop a row below passes a spy for. A callback the component declares ITSELF (not one of the native
// button's) that is missing here fails to compile; test/rendered.test.tsx checks a row really creates each spy.
export const callbacks = declareCallbacks<ButtonProps, ComponentPropsWithRef<'button'>>()(['onClick', 'onMouseDown', 'onPointerDown', 'onKeyDown']);

// Declared ONCE per component, with its reason, and counted by test/rendered.test.tsx: `type` is a default (`button`), not a
// lock: a caller passes `submit` or `reset`. Every other owned attribute must hold.
export const overridable: Overridable = { Button: { type: 'a default of button: a caller passes submit or reset' } };
const TYPE_IS_A_DEFAULT = ['type'];

// One row per interesting state of Button. The wrapper <div> gives the click probe something non-interactive to press.
export const rows: readonly Row[] = [
  {
    component: 'Button',
    state: 'default, with every callback a caller can pass',
    overridable: TYPE_IS_A_DEFAULT,
    render: (spy) => (
      <div>
        <Button onClick={spy('onClick')} onMouseDown={spy('onMouseDown')} onPointerDown={spy('onPointerDown')} onKeyDown={spy('onKeyDown')}>
          Save
        </Button>
      </div>
    ),
  },
  { component: 'Button', state: 'secondary, small', overridable: TYPE_IS_A_DEFAULT, render: (spy) => <Button variant="secondary" size="sm" onClick={spy('onClick')}>Cancel</Button> },
  { component: 'Button', state: 'destructive, extra large', overridable: TYPE_IS_A_DEFAULT, render: (spy) => <Button variant="destructive" size="xl" onClick={spy('onClick')}>Delete</Button> },
  { component: 'Button', state: 'disabled', overridable: TYPE_IS_A_DEFAULT, render: (spy) => <Button disabled onClick={spy('onClick')}>Save</Button> },
  {
    component: 'Button',
    state: 'loading',
    overridable: TYPE_IS_A_DEFAULT,
    render: (spy) => <Button loading onClick={spy('onClick')}>Save</Button>,
  },
  { component: 'Button', state: 'icon only, named by aria-label', overridable: TYPE_IS_A_DEFAULT, render: (spy) => <Button aria-label="Close" leadingIcon={<svg aria-hidden="true" focusable="false" />} onClick={spy('onClick')} /> },
  { component: 'Button', state: 'icon only, loading', overridable: TYPE_IS_A_DEFAULT, render: (spy) => <Button aria-label="Close" loading leadingIcon={<svg aria-hidden="true" focusable="false" />} onClick={spy('onClick')} /> },
  { component: 'Button', state: 'leading and trailing icons', overridable: TYPE_IS_A_DEFAULT, render: (spy) => <Button leadingIcon="+" trailingIcon=">" onClick={spy('onClick')}>Add</Button> },
  { component: 'Button', state: 'leading and trailing icons, loading', overridable: TYPE_IS_A_DEFAULT, render: (spy) => <Button loading leadingIcon="+" trailingIcon=">" onClick={spy('onClick')}>Add</Button> },
  {
    component: 'Button',
    state: 'submit inside a form, next to plain text',
    render: (spy) => (
      <form onSubmit={spy('onSubmit')}>
        <p>Name</p>
        <Button type="submit">Send</Button>
      </form>
    ),
  },
];
