import { Button } from '../../src/index.ts';
import type { Row } from '../support/rendered.ts';

// One row per interesting state of Button. The wrapper <div> gives the click probe something non-interactive to press.
export const rows: readonly Row[] = [
  {
    component: 'Button',
    state: 'default, with every callback a caller can pass',
    render: (spy) => (
      <div>
        <Button onClick={spy('onClick')} onMouseDown={spy('onMouseDown')} onPointerDown={spy('onPointerDown')} onKeyDown={spy('onKeyDown')}>
          Save
        </Button>
      </div>
    ),
  },
  { component: 'Button', state: 'secondary, small', render: (spy) => <Button variant="secondary" size="sm" onClick={spy('onClick')}>Cancel</Button> },
  { component: 'Button', state: 'destructive, extra large', render: (spy) => <Button variant="destructive" size="xl" onClick={spy('onClick')}>Delete</Button> },
  { component: 'Button', state: 'disabled', render: (spy) => <Button disabled onClick={spy('onClick')}>Save</Button> },
  {
    component: 'Button',
    state: 'loading',
    render: (spy) => <Button loading onClick={spy('onClick')}>Save</Button>,
    locked: {
      selector: 'button',
      attrs: { 'aria-disabled': 'true', 'aria-busy': 'true' },
      opposed: (spy) => <Button loading aria-disabled={false} aria-busy={false} onClick={spy('onClick')}>Save</Button>,
    },
  },
  { component: 'Button', state: 'icon only, named by aria-label', render: (spy) => <Button aria-label="Close" leadingIcon={<svg aria-hidden="true" focusable="false" />} onClick={spy('onClick')} /> },
  { component: 'Button', state: 'leading and trailing icons', render: (spy) => <Button leadingIcon="+" trailingIcon=">" onClick={spy('onClick')}>Add</Button> },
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
