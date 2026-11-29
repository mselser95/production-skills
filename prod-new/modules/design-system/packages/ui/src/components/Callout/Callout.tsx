import type { ComponentPropsWithRef, ReactNode } from 'react';
import { cx } from '../../internal/cx.ts';
import { isPresent } from '../../internal/present.ts';
import './Callout.css';

/** One tone per `color.feedback.<name>` group of the theme contract: info, positive (success), caution (warning), negative (danger). */
export const CALLOUT_TONES = ['info', 'success', 'warning', 'danger'] as const;
export type CalloutTone = (typeof CALLOUT_TONES)[number];

/** `none` writes no role (a static message); `status` and `alert` are the two live-region roles, for a message that appears or changes after load. */
export const CALLOUT_ROLES = ['none', 'status', 'alert'] as const;
export type CalloutRole = (typeof CALLOUT_ROLES)[number];

export type CalloutProps = Omit<ComponentPropsWithRef<'div'>, 'role' | 'title' | 'aria-live' | 'aria-atomic' | 'aria-relevant'> & {
  tone?: CalloutTone;
  /** `none` (default): no role, the message is read in page order. `status`: polite live region. `alert`: assertive live region. */
  role?: CalloutRole;
  /** Optional bold first line. Not a heading element: it does not enter the document outline. */
  title?: ReactNode;
};

/** What the component owns besides the role: the role decides how a change is announced, so a caller's live-region attributes are not forwarded. */
const OWNED = { 'aria-live': undefined, 'aria-atomic': undefined, 'aria-relevant': undefined } as const;

/**
 * An inline message. A live-region role announces a CHANGE, never content that was already on the page when it loaded, so the
 * default writes no role at all; a caller who inserts or updates the callout after load opts in with `status` (polite) or
 * `alert` (assertive, interrupts). At run time a role outside that list (a cast) writes no role, and `aria-live`, `aria-atomic` and
 * `aria-relevant` are never forwarded: the role decides. The tone is a colour plus a border style, and the words must say it too.
 */
export function Callout({ tone = 'info', role = 'none', title, className, children, ref, ...rest }: CalloutProps) {
  const live = role === 'status' || role === 'alert' ? { role } : {};
  return (
    <div {...rest} {...OWNED} ref={ref} {...live} className={cx('ds-callout', `ds-callout--${tone}`, className)}>
      {isPresent(title) ? <p className="ds-callout__title">{title}</p> : null}
      <div className="ds-callout__body">{children}</div>
    </div>
  );
}
