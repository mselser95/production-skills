import { useLayoutEffect, useRef } from 'react';
import type { ChangeEvent, ComponentPropsWithRef, ReactElement, ReactNode } from 'react';
import { cx } from '../../internal/cx.ts';
import { useMergedRef } from '../../internal/mergeRefs.ts';
import { useUnnamedReport } from '../../internal/name.ts';
import type { Named } from '../../internal/name.ts';
import { isPresent } from '../../internal/present.ts';
import './Checkbox.css';

export type CheckboxProps<L extends string = string> = Omit<ComponentPropsWithRef<'input'>, 'type' | 'role' | 'children'> &
  Named<L> & {
    children?: ReactNode;
    /**
     * The mixed state. It is a PROPERTY of the DOM element (there is no attribute for it), written before paint when the prop
     * changes. CONTROLLED (`checked` given) and still mixed: the parent owns the state, so it is written again after every change event, even when the caller's handler throws, because a
     * click clears it natively and a render that never happens (a handler that does nothing, a parent that sets the same state)
     * would not bring it back. UNCONTROLLED: the user's click ends the mixed state and it stays ended until the prop changes.
     */
    indeterminate?: boolean;
  };

/**
 * A native `<input type="checkbox">` inside its `<label>`: the label text is part of the click target and the accessible name,
 * or pass `aria-label` / `aria-labelledby` (the types require one of the three). Everything else a caller passes lands on the
 * native input. The component owns `type` and `role` (a caller's `role` is dropped). With no content and no non-blank name (a `string` that
 * is empty at run time) it still renders, and reports once in development.
 */
export function Checkbox<L extends string = string>(props: CheckboxProps<L>): ReactElement;
export function Checkbox({ indeterminate = false, className, children, onChange, ref, ...rest }: CheckboxProps): ReactElement {
  useUnnamedReport('Checkbox', { children, 'aria-label': rest['aria-label'], 'aria-labelledby': rest['aria-labelledby'] });
  const own = useRef<HTMLInputElement | null>(null);
  const merged = useMergedRef(own, ref);
  const controlled = rest.checked !== undefined;
  useLayoutEffect(() => {
    if (own.current !== null) own.current.indeterminate = indeterminate;
  }, [indeterminate]);
  const handleChange = (event: ChangeEvent<HTMLInputElement>): void => {
    const element = event.currentTarget;
    try {
      onChange?.(event);
    } finally {
      // only a box the prop says is mixed is written back: a caller who sets the property in its own handler is not overwritten,
      // and a flip to false inside the handler is applied by the layout effect when the prop changes
      if (controlled && indeterminate) element.indeterminate = true;
    }
  };
  return (
    <label className={cx('ds-checkbox', rest.disabled === true && 'ds-checkbox--disabled')}>
      <input {...rest} ref={merged} className={cx('ds-checkbox__control', className)} onChange={handleChange} type="checkbox" role={undefined} />
      {isPresent(children) ? <span className="ds-checkbox__label">{children}</span> : null}
    </label>
  );
}
