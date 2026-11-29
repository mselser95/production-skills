import type { ComponentPropsWithRef, MouseEvent, ReactNode } from 'react';
import { cx } from '../../internal/cx.ts';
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
      {loading ? <span className="ds-button__spinner" aria-hidden="true" /> : null}
      {leadingIcon !== undefined && leadingIcon !== null ? (
        <span className="ds-button__icon" aria-hidden="true">
          {leadingIcon}
        </span>
      ) : null}
      {children !== undefined && children !== null ? <span className="ds-button__label">{children}</span> : null}
      {trailingIcon !== undefined && trailingIcon !== null ? (
        <span className="ds-button__icon" aria-hidden="true">
          {trailingIcon}
        </span>
      ) : null}
    </button>
  );
}
