import { useEffect, useRef } from 'react';
import type { ComponentPropsWithRef } from 'react';
import { cx } from '../../internal/cx.ts';
import { useMergedRef } from '../../internal/mergeRefs.ts';
import { isPresent } from '../../internal/present.ts';
import './Checkbox.css';

export interface CheckboxProps extends Omit<ComponentPropsWithRef<'input'>, 'type'> {
  /**
   * The mixed state. It is a PROPERTY of the DOM element (there is no attribute for it), so it is written to the element after every
   * render: a click clears it natively, and a controlled parent that still says `indeterminate` gets it back.
   */
  indeterminate?: boolean;
}

/**
 * A native `<input type="checkbox">` inside its `<label>`: the label text is part of the click target and the accessible name
 * (or pass `aria-label` and no children). Everything else a caller passes lands on the native input. The component owns `type`.
 */
export function Checkbox({ indeterminate = false, className, children, ref, ...rest }: CheckboxProps) {
  const own = useRef<HTMLInputElement | null>(null);
  const merged = useMergedRef(own, ref);
  useEffect(() => {
    if (own.current !== null) own.current.indeterminate = indeterminate;
  });
  return (
    <label className={cx('ds-checkbox', rest.disabled === true && 'ds-checkbox--disabled')}>
      <input {...rest} ref={merged} className={cx('ds-checkbox__control', className)} type="checkbox" />
      {isPresent(children) ? <span className="ds-checkbox__label">{children}</span> : null}
    </label>
  );
}
