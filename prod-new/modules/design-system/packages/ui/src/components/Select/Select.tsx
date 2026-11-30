import type { ComponentPropsWithRef, ReactNode } from 'react';
import { cx } from '../../internal/cx.ts';
import { useFieldId } from '../../internal/fieldId.ts';
import { isPresent } from '../../internal/present.ts';
import './Select.css';

/**
 * `multiple` and `size` are not props (a select with either renders a list box, a different control), and the value is a single string or
 * number, never an array (the array form is the multiple-select value). `role` is owned: a native select already has the combobox role.
 */
export interface SelectProps extends Omit<ComponentPropsWithRef<'select'>, 'role' | 'multiple' | 'size' | 'value' | 'defaultValue'> {
  /** The visible label, tied to the control by `for`/`id`. Required: the first option is not a name. */
  label: ReactNode;
  /** Help text under the label, tied to the control with `aria-describedby`. */
  hint?: ReactNode;
  /** Marks the control invalid with no message of its own (`aria-invalid`), for an error a group or a form text already carries. */
  invalid?: boolean;
  /**
   * Error message under the control. Its presence marks the control invalid (`aria-invalid`) and ties the message to the control with
   * `aria-describedby`; it sits in a `role="alert"` element, so it is announced when it appears and focus stays where it was.
   */
  error?: ReactNode;
  /**
   * The text of the conventional first option: an empty value, disabled, a child of the select itself (not of a group). With `required`, the
   * browser's constraint validation fires while it is the selected option. A caller who passes no `value` and no `defaultValue` gets it selected.
   */
  placeholder?: string;
  /** The selected value of a controlled select. */
  value?: string | number;
  /** The initial value of an uncontrolled select. */
  defaultValue?: string | number;
}

/**
 * A native single-select `<select>` with a programmatically associated `<label>`, optional hint and error. The options are the caller's own
 * native `<option>` and `<optgroup>` children. Everything else a caller passes (`className`, `name`, `autoComplete`, `value` or `defaultValue`,
 * handlers, `ref`) lands on the native select. The component owns `role`, `multiple` and `size` (dropped when passed through a cast),
 * `aria-invalid` and `aria-describedby` (a caller's `aria-describedby` is kept and extended). It never changes context on its own: `onChange` is the caller's.
 */
export function Select({ label, hint, error, invalid = false, placeholder, id, className, disabled, required, value, defaultValue, children, 'aria-describedby': describedBy, ref, ...rest }: SelectProps) {
  const fieldId = useFieldId(id, 'Select');
  const hintId = `${fieldId}-hint`;
  const errorId = `${fieldId}-error`;
  const hasHint = isPresent(hint);
  const hasError = isPresent(error);
  const hasPlaceholder = typeof placeholder === 'string' && placeholder !== '';
  const describedby = [describedBy, hasHint ? hintId : undefined, hasError ? errorId : undefined].filter((part): part is string => typeof part === 'string' && part !== '').join(' ');
  const initial = value === undefined ? (defaultValue ?? (hasPlaceholder ? '' : undefined)) : undefined;
  return (
    <div className={cx('ds-select', disabled === true && 'ds-select--disabled')}>
      <label className="ds-select__label" htmlFor={fieldId}>
        {label}
        {required === true ? (
          <span className="ds-select__required" aria-hidden="true">
            *
          </span>
        ) : null}
      </label>
      {hasHint ? (
        <p id={hintId} className="ds-select__hint">
          {hint}
        </p>
      ) : null}
      <select
        {...rest}
        ref={ref}
        id={fieldId}
        className={cx('ds-select__control', className)}
        disabled={disabled}
        required={required}
        value={value}
        defaultValue={initial}
        multiple={undefined}
        size={undefined}
        role={undefined}
        aria-invalid={invalid || hasError ? true : undefined}
        aria-describedby={describedby === '' ? undefined : describedby}
      >
        {hasPlaceholder ? (
          <option value="" disabled>
            {placeholder}
          </option>
        ) : null}
        {children}
      </select>
      {hasError ? (
        <p id={errorId} className="ds-select__error" role="alert">
          {error}
        </p>
      ) : null}
    </div>
  );
}
