import type { ComponentPropsWithRef } from 'react';
import { cx } from '../../internal/cx.ts';
import { isPresent } from '../../internal/present.ts';
import './Switch.css';

export type SwitchProps = Omit<ComponentPropsWithRef<'input'>, 'type' | 'role'>;

/**
 * A native `<input type="checkbox" role="switch">` inside its `<label>`. The on/off state is the input's own `checked` (read by
 * assistive technology as the switch state: no `aria-checked`, which ARIA in HTML asks authors not to put on a native checkbox),
 * Space toggles it, and the label text is part of the click target. The component owns `type` and `role`.
 */
export function Switch({ className, children, ref, ...rest }: SwitchProps) {
  return (
    <label className={cx('ds-switch', rest.disabled === true && 'ds-switch--disabled')}>
      <input {...rest} ref={ref} className={cx('ds-switch__control', className)} type="checkbox" role="switch" />
      <span className="ds-switch__track" aria-hidden="true">
        <span className="ds-switch__thumb" />
      </span>
      {isPresent(children) ? <span className="ds-switch__label">{children}</span> : null}
    </label>
  );
}
