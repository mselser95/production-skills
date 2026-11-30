import type { ComponentPropsWithRef, MouseEvent, ReactNode } from 'react';
import { cx } from '../../internal/cx.ts';
import { isPresent } from '../../internal/present.ts';
import './Button.css';

/** Variants the theme contract can express: one per `color.action.<name>` group. */
export const BUTTON_VARIANTS = ['primary', 'secondary', 'destructive'] as const;
export type ButtonVariant = (typeof BUTTON_VARIANTS)[number];

/** Sizes the theme contract can express: one per `controlHeight.<name>`. */
export const BUTTON_SIZES = ['sm', 'md', 'lg', 'xl'] as const;
export type ButtonSize = (typeof BUTTON_SIZES)[number];

export interface ButtonProps extends ComponentPropsWithRef<'button'> {
  variant?: ButtonVariant;
  size?: ButtonSize;
  /**
   * Busy state. The button stays focusable (`aria-disabled`, not `disabled`), announces `aria-busy`, and neither calls
   * `onClick` nor submits its form.
   */
  loading?: boolean;
  /** Decorative icon before the label. Hidden from assistive technology: the name comes from the children. */
  leadingIcon?: ReactNode;
  /** Decorative icon after the label. Hidden from assistive technology: the name comes from the children. */
  trailingIcon?: ReactNode;
}

/**
 * A native `<button type="button">`. Every native button attribute passes through; `ref` is a plain prop (React 19).
 * Enter and Space activation, focus order and the `disabled` semantics are the browser's.
 */
export function Button({
  variant = 'primary',
  size = 'md',
  loading = false,
  leadingIcon,
  trailingIcon,
  type = 'button',
  className,
  onClick,
  children,
  ref,
  ...rest
}: ButtonProps) {
  const handleClick = (event: MouseEvent<HTMLButtonElement>): void => {
    if (loading) {
      // aria-disabled does not stop a submit button from submitting: stop it here.
      event.preventDefault();
      return;
    }
    onClick?.(event);
  };
  // React renders nothing for null, undefined, a boolean or the empty string: none of them is a label or an icon (isPresent).
  const has = isPresent;
  const spinner = <span className="ds-button__spinner" aria-hidden="true" />;
  // One rule: the button does not change size when it starts loading. The spinner takes the place of the icon: the leading one, or, with
  // no label and no leading icon, the trailing one. It is drawn over the slot, which keeps its size (see .ds-button__icon--busy). Only a
  // button with no icon to take over (a label alone) gets the spinner beside the label, and it is wider while it loads.
  const overLeading = loading && has(leadingIcon);
  const overTrailing = loading && !has(children) && !has(leadingIcon) && has(trailingIcon);
  const beside = loading && !overLeading && !overTrailing;
  return (
    <button
      {...rest}
      ref={ref}
      type={type}
      className={cx('ds-button', `ds-button--${variant}`, `ds-button--${size}`, loading && 'ds-button--loading', className)}
      aria-busy={loading ? true : rest['aria-busy']}
      aria-disabled={loading ? true : rest['aria-disabled']}
      onClick={handleClick}
    >
      {beside ? spinner : null}
      {has(leadingIcon) ? (
        <span className={cx('ds-button__icon', overLeading && 'ds-button__icon--busy')} aria-hidden="true">
          {leadingIcon}
          {overLeading ? spinner : null}
        </span>
      ) : null}
      {has(children) ? <span className="ds-button__label">{children}</span> : null}
      {has(trailingIcon) ? (
        <span className={cx('ds-button__icon', overTrailing && 'ds-button__icon--busy')} aria-hidden="true">
          {trailingIcon}
          {overTrailing ? spinner : null}
        </span>
      ) : null}
    </button>
  );
}
