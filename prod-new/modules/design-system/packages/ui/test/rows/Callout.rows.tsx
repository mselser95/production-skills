import type { ComponentPropsWithRef } from 'react';
import { Callout } from '../../src/index.ts';
import type { CalloutProps } from '../../src/index.ts';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// A callout is not interactive and takes no callback in any row; the native div declares none of its own.
export const callbacks = declareCallbacks<CalloutProps, ComponentPropsWithRef<'div'>>()([]);

// `role` is the component's own prop, not rest: nothing a caller passes through rest can override an owned attribute.
export const overridable: Overridable = {};

export const rows: readonly Row[] = [
  { component: 'Callout', state: 'default: info, no role (a static message)', render: () => <Callout>Your changes are saved automatically.</Callout> },
  { component: 'Callout', state: 'success with a title', render: () => <Callout tone="success" title="Saved">Your profile was updated.</Callout> },
  { component: 'Callout', state: 'warning, announced politely (role status)', render: () => <Callout tone="warning" role="status" title="Heads up">Your plan ends in 3 days.</Callout> },
  { component: 'Callout', state: 'danger, announced assertively (role alert)', render: () => <Callout tone="danger" role="alert" title="Error">Payment failed.</Callout> },
  { component: 'Callout', state: 'danger with an explicit none role', render: () => <Callout tone="danger" role="none">This key was revoked on Monday.</Callout> },
];
