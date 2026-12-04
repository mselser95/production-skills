import type { ComponentPropsWithRef } from 'react';
import { Button } from '../../src/index.ts';
import { EmptyState } from '../../src/components/EmptyState/EmptyState.tsx';
import type { EmptyStateProps } from '../../src/components/EmptyState/EmptyState.tsx';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// An empty state is a static region and takes no callback of its own; the action is the caller's element and carries its own.
export const callbacks = declareCallbacks<EmptyStateProps, ComponentPropsWithRef<'div'>>()([]);

// The component owns the role (none); a caller may override nothing through rest.
export const overridable: Overridable = {};

export const rows: readonly Row[] = [
  { component: 'EmptyState', state: 'heading and description', render: () => <EmptyState heading="No projects" headingLevel={2} description="Create a project to get started." /> },
  { component: 'EmptyState', state: 'heading only, at level 3', render: () => <EmptyState heading="Nothing here yet" headingLevel={3} /> },
  { component: 'EmptyState', state: 'with a decorative icon', render: () => <EmptyState heading="No results" headingLevel={2} description="Try a different search." icon={<svg viewBox="0 0 16 16" width="16" height="16" focusable="false"><circle cx="8" cy="8" r="6" /></svg>} /> },
  {
    component: 'EmptyState',
    state: 'with an action (a Button) and a caller class',
    // The action is the package's own Button (what a consumer passes here); the host wrapper carries the marker, since the control is the caller's content.
    render: () => (
      <EmptyState className="extra" heading="No invoices" headingLevel={2} description="Invoices appear after your first payment.">
        <div data-row-content="">
          <Button className="extra">Add payment method</Button>
        </div>
      </EmptyState>
    ),
  },
];
