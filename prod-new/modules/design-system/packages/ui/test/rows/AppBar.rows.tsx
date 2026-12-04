import type { ComponentPropsWithRef } from 'react';
import { AppBar } from '../../src/components/AppBar/AppBar.tsx';
import type { AppBarProps } from '../../src/components/AppBar/AppBar.tsx';
import { Button } from '../../src/components/Button/Button.tsx';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// A bar is a container and takes no callback in any row; the native element declares none of its own.
export const callbacks = declareCallbacks<AppBarProps, ComponentPropsWithRef<'header'>>()([]);

// The component owns role (not a prop); a caller may override none.
export const overridable: Overridable = {};

export const rows: readonly Row[] = [
  { component: 'AppBar', state: 'with a title at level 1', render: () => <AppBar heading="Dashboard" headingLevel={1}><span>Middle</span></AppBar> },
  { component: 'AppBar', state: 'sticky, text only', render: () => <AppBar position="sticky" start={<span>Brand</span>} end={<span>Account</span>}><span>Middle</span></AppBar> },
  {
    component: 'AppBar',
    state: 'a control as the middle content, with a caller class',
    render: () => (
      <AppBar className="extra" start={<span>Brand</span>}>
        <div data-row-content="">
          <Button className="extra">Sign out</Button>
        </div>
      </AppBar>
    ),
  },
];
