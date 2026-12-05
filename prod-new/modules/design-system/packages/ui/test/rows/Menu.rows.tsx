import type { ComponentPropsWithRef } from 'react';
import { Menu } from '../../src/index.ts';
import type { MenuItem, MenuProps } from '../../src/index.ts';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// The menu declares no callback of its own on the trigger (an item's onSelect is a field of the item, not a prop of the component);
// the native ones a row passes a spy for are the trigger's click and key handlers.
export const callbacks = declareCallbacks<MenuProps, ComponentPropsWithRef<'button'>>()(['onClick', 'onKeyDown']);

// A caller may override none of the attributes the component owns (type, role, aria-haspopup, aria-expanded, aria-controls).
export const overridable: Overridable = {};

// The rows draw the closed menu: the list exists only while open, and opening it moves focus (which a row must not do on mount).
const items: readonly MenuItem[] = [
  { id: 'rename', label: 'Rename', onSelect: () => undefined },
  { id: 'duplicate', label: 'Duplicate', onSelect: () => undefined, disabled: true },
  { id: 'delete', label: 'Delete', onSelect: () => undefined },
];

export const rows: readonly Row[] = [
  {
    component: 'Menu',
    state: 'closed, named by its text, with every callback a caller can pass',
    render: (spy) => (
      <Menu items={items} onClick={spy('onClick')} onKeyDown={spy('onKeyDown')}>
        Actions
      </Menu>
    ),
  },
  { component: 'Menu', state: 'closed, named by aria-label (an icon-only trigger)', render: () => <Menu items={items} aria-label="More actions">
        <svg viewBox="0 0 12 4" width="12" height="4" focusable="false" aria-hidden="true">
          <circle cx="2" cy="2" r="1.5" fill="currentColor" />
          <circle cx="6" cy="2" r="1.5" fill="currentColor" />
          <circle cx="10" cy="2" r="1.5" fill="currentColor" />
        </svg>
      </Menu> },
  { component: 'Menu', state: 'closed trigger, disabled', render: () => <Menu items={items} disabled>Actions</Menu> },
  { component: 'Menu', state: 'closed, no items', render: () => <Menu items={[]}>Actions</Menu> },
];
