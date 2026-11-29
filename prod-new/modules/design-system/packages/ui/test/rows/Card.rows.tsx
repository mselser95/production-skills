import type { ComponentPropsWithRef } from 'react';
import { Card } from '../../src/index.ts';
import type { CardProps } from '../../src/index.ts';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// A card is a container and takes no callback in any row; the native element declares none of its own.
export const callbacks = declareCallbacks<CardProps, ComponentPropsWithRef<'article'>>()([]);

// The component owns role, aria-label and aria-labelledby (not props); a caller may override none.
export const overridable: Overridable = {};

export const rows: readonly Row[] = [
  { component: 'Card', state: 'with a heading at level 2', render: () => <Card heading="Billing" headingLevel={2}><p>Plan details</p></Card> },
  { component: 'Card', state: 'with a heading at level 4', render: () => <Card heading="Usage" headingLevel={4}><p>Seats in use</p></Card> },
  { component: 'Card', state: 'without a heading (a plain div)', render: () => <Card><p>Just content</p></Card> },
  { component: 'Card', state: 'a control inside, with a caller class', render: () => <Card className="extra" heading="Danger zone" headingLevel={3}><button type="button" data-row-content="">Delete</button></Card> },
];
