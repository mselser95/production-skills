import type { ComponentPropsWithRef } from 'react';
import { IconButton } from '../../src/index.ts';
import type { IconButtonProps } from '../../src/index.ts';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// The callbacks a row passes a spy for (all native: an icon button declares none of its own).
export const callbacks = declareCallbacks<IconButtonProps, ComponentPropsWithRef<'button'>>()(['onClick', 'onKeyDown']);

// Like Button, `type` is a default (`button`): a caller passes submit or reset. Every other owned attribute must hold.
export const overridable: Overridable = { IconButton: { type: 'a default of button, as on Button: a caller passes submit or reset' } };
const TYPE_IS_A_DEFAULT = ['type'];

const IMAGE = "data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='100' height='100'%3E%3Crect width='100' height='100' fill='gray'/%3E%3C/svg%3E";
const icon = <svg aria-hidden="true" focusable="false" />;

export const rows: readonly Row[] = [
  {
    component: 'IconButton',
    state: 'default, named by aria-label, with every callback a caller can pass',
    overridable: TYPE_IS_A_DEFAULT,
    render: (spy) => (
      <div>
        <IconButton aria-label="Close" onClick={spy('onClick')} onKeyDown={spy('onKeyDown')}>
          {icon}
        </IconButton>
      </div>
    ),
  },
  {
    component: 'IconButton',
    state: 'named by aria-labelledby',
    overridable: TYPE_IS_A_DEFAULT,
    render: (spy) => (
      <div>
        <span id="icon-button-label">Close dialog</span>
        <IconButton aria-labelledby="icon-button-label" onClick={spy('onClick')}>
          {icon}
        </IconButton>
      </div>
    ),
  },
  { component: 'IconButton', state: 'secondary, small', overridable: TYPE_IS_A_DEFAULT, render: (spy) => <IconButton aria-label="Edit" variant="secondary" size="sm" onClick={spy('onClick')}>{icon}</IconButton> },
  { component: 'IconButton', state: 'destructive, extra large', overridable: TYPE_IS_A_DEFAULT, render: (spy) => <IconButton aria-label="Delete" variant="destructive" size="xl" onClick={spy('onClick')}>{icon}</IconButton> },
  { component: 'IconButton', state: 'disabled', overridable: TYPE_IS_A_DEFAULT, render: (spy) => <IconButton aria-label="Close" disabled onClick={spy('onClick')}>{icon}</IconButton> },
  { component: 'IconButton', state: 'loading', overridable: TYPE_IS_A_DEFAULT, render: (spy) => <IconButton aria-label="Save" loading onClick={spy('onClick')}>{icon}</IconButton> },
  { component: 'IconButton', state: 'a text glyph as the icon', overridable: TYPE_IS_A_DEFAULT, render: (spy) => <IconButton aria-label="Go to next page" onClick={spy('onClick')}>Go</IconButton> },
  {
    component: 'IconButton',
    state: 'an image as the icon (a data URL: no network), larger than the icon box',
    overridable: TYPE_IS_A_DEFAULT,
    render: (spy) => <IconButton aria-label="Profile" onClick={spy('onClick')}><img alt="" width="100" height="100" src={IMAGE} /></IconButton>,
  },
  {
    component: 'IconButton',
    state: 'submit inside a form, next to plain text',
    render: (spy) => (
      <form onSubmit={spy('onSubmit')}>
        <p>Query</p>
        <IconButton aria-label="Search" type="submit">
          {icon}
        </IconButton>
      </form>
    ),
  },
];
