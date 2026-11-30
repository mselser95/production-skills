import type { ReactElement, ReactNode } from 'react';
import { cx } from '../../internal/cx.ts';
import { useUnnamedReport } from '../../internal/name.ts';
import type { NamedByAttribute } from '../../internal/name.ts';
import { Button } from '../Button/Button.tsx';
import type { ButtonProps } from '../Button/Button.tsx';
import './IconButton.css';

export type IconButtonProps<L extends string = string> = Omit<ButtonProps, 'children' | 'leadingIcon' | 'trailingIcon'> &
  NamedByAttribute<L> & {
    /** The graphic, passed inline by the caller (the package ships no icon set). Decorative: hidden from assistive technology. */
    children: ReactNode;
  };

/**
 * A `Button` whose only content is an icon. It renders the Button component (so the native `<button type="button">`, the
 * `disabled` and `loading` states, the `type` default and the owned `aria-busy` / `aria-disabled` are Button's own, not a copy)
 * with the graphic in the decorative icon slot (while `loading`, the spinner takes its place, so the size does not change). The accessible name is `aria-label` or `aria-labelledby` and the types require
 * one: a nameless icon button does not compile. There is no toggle (pressed) state because Button has none. The two Button slots are
 * not accepted by the types and are dropped at run time too (an object typed as `ButtonProps` can be spread in without an error). A
 * name that is blank at run time (a `string` that is empty) still renders, and is reported once in development.
 */
export function IconButton<L extends string = string>(props: IconButtonProps<L>): ReactElement;
export function IconButton({ size = 'md', loading = false, className, children, ...rest }: IconButtonProps): ReactElement {
  useUnnamedReport('IconButton', { 'aria-label': rest['aria-label'], 'aria-labelledby': rest['aria-labelledby'] }, true);
  // While loading the spinner REPLACES the icon (no slot is rendered, so the icon is not in the tree): the box stays as wide as it is tall (`min-inline-size`), so a graphic or a short text glyph never changes the size of the button.
  return <Button {...rest} size={size} loading={loading} className={cx('ds-icon-button', `ds-icon-button--${size}`, className)} leadingIcon={loading ? undefined : children} trailingIcon={undefined} />;
}
