import type { ComponentPropsWithRef } from 'react';
import { BADGE_TONES, Badge } from '../../src/index.ts';
import type { BadgeProps } from '../../src/index.ts';
import { declareCallbacks } from '../support/rendered.ts';
import type { Overridable, Row } from '../support/rendered.ts';

// A badge is not interactive and takes no callback in any row; the native span declares none of its own.
export const callbacks = declareCallbacks<BadgeProps, ComponentPropsWithRef<'span'>>()([]);

// A caller may override none of the attributes the component owns (role, tabindex and the live-region attributes are not props).
export const overridable: Overridable = {};

export const rows: readonly Row[] = [
  { component: 'Badge', state: 'default (neutral)', render: () => <Badge>Draft</Badge> },
  ...BADGE_TONES.filter((tone) => tone !== 'neutral').map((tone): Row => ({ component: 'Badge', state: `tone ${tone}, the text says what it is`, render: () => <Badge tone={tone}>{`Status: ${tone}`}</Badge> })),
  { component: 'Badge', state: 'beside plain text, with a caller class', render: () => <p>Invoice <Badge className="extra" tone="success">Paid</Badge></p> },
];
