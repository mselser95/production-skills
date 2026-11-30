import type { ComponentPropsWithRef, ReactElement, ReactNode } from 'react';
import { cx } from '../../internal/cx.ts';
import { useUnnamedReport } from '../../internal/name.ts';
import type { Named } from '../../internal/name.ts';
import { isPresent } from '../../internal/present.ts';
import './Switch.css';

export type SwitchProps<L extends string = string> = Omit<ComponentPropsWithRef<'input'>, 'type' | 'role' | 'aria-checked' | 'children'> & Named<L> & { children?: ReactNode };

/**
 * A native `<input type="checkbox" role="switch">` inside its `<label>`. The on/off state is the input's own `checked` (read by
 * assistive technology as the switch state: no `aria-checked`, which ARIA in HTML asks authors not to put on a native checkbox),
 * Space toggles it, and the label text is part of the click target. The component owns `type`, `role` and `aria-checked`: a
 * caller's `role` and `aria-checked` are dropped. A name is required by the types (children, `aria-label` or `aria-labelledby`); with
 * none at run time (a `string` that is empty) it still renders, and reports once in development.
 */
export function Switch<L extends string = string>(props: SwitchProps<L>): ReactElement;
export function Switch({ className, children, ref, ...rest }: SwitchProps): ReactElement {
  useUnnamedReport('Switch', { children, 'aria-label': rest['aria-label'], 'aria-labelledby': rest['aria-labelledby'] });
  return (
    <label className={cx('ds-switch', rest.disabled === true && 'ds-switch--disabled')}>
      <input {...rest} ref={ref} className={cx('ds-switch__control', className)} type="checkbox" role="switch" aria-checked={undefined} />
      <span className="ds-switch__track" aria-hidden="true">
        <span className="ds-switch__thumb" />
      </span>
      {isPresent(children) ? <span className="ds-switch__label">{children}</span> : null}
    </label>
  );
}
