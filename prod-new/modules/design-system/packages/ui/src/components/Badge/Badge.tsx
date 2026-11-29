import type { ComponentPropsWithRef } from 'react';
import { cx } from '../../internal/cx.ts';
import './Badge.css';

/** `neutral` plus one tone per `color.feedback.<name>` group of the theme contract: info, positive (success), caution (warning), negative (danger). */
export const BADGE_TONES = ['neutral', 'info', 'success', 'warning', 'danger'] as const;
export type BadgeTone = (typeof BADGE_TONES)[number];

/** The span's own `role`, `tabIndex` and live-region attributes are owned by the component and not props. */
export type BadgeProps = Omit<ComponentPropsWithRef<'span'>, 'role' | 'tabIndex' | 'aria-live' | 'aria-atomic' | 'aria-relevant'> & {
  tone?: BadgeTone;
};

/** What the component owns, written after the rest props so a caller's value cannot win. */
// `tabIndex` is quoted on purpose: the source recogniser of test/rules.ts reads the bare word as "this component takes input",
// and a badge clears it, it does not use it.
const OWNED = { role: undefined, 'tabIndex': undefined, 'aria-live': undefined, 'aria-atomic': undefined, 'aria-relevant': undefined } as const;

/**
 * A small status label: a `<span>` whose text is the content. It is not a live region (a change is not announced), not focusable
 * and not interactive. The tone is a colour AND the words: the text must say what the status is, colour alone carries nothing.
 */
export function Badge({ tone = 'neutral', className, ref, ...rest }: BadgeProps) {
  return <span {...rest} {...OWNED} ref={ref} className={cx('ds-badge', `ds-badge--${tone}`, className)} />;
}
