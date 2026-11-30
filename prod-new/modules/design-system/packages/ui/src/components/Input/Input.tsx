import type { ComponentPropsWithRef, ReactNode } from 'react';
import { cx } from '../../internal/cx.ts';
import { useFieldId } from '../../internal/fieldId.ts';
import { isPresent } from '../../internal/present.ts';
import './Input.css';

/** The input types the component allows: all keep a text-entry role (`textbox`, or `searchbox` for `search`). No password field yet. */
export const INPUT_TYPES = ['text', 'email', 'url', 'tel', 'search'] as const;
export type InputType = (typeof INPUT_TYPES)[number];

export interface InputProps extends Omit<ComponentPropsWithRef<'input'>, 'type' | 'role' | 'children'> {
  /** One of `INPUT_TYPES`; anything else (a cast) falls back to `text` at run time. */
  type?: InputType;
  /** The visible label, tied to the field by `for`/`id`. Required: a placeholder is not a name. */
  label: ReactNode;
  /** Help text under the label, tied to the field with `aria-describedby`. */
  hint?: ReactNode;
  /** Marks the field invalid with no message of its own (`aria-invalid`), for an error a group or a form text already carries. */
  invalid?: boolean;
  /**
   * Error message under the field. Its presence marks the field invalid (`aria-invalid`) and ties the message to the field with
   * `aria-describedby`; it sits in a `role="alert"` element, so it is announced when it appears and focus stays where it was.
   */
  error?: ReactNode;
}

/**
 * A native `<input>` (type text, email, url, tel or search) with a programmatically associated `<label>`, optional hint and error. Everything else a caller
 * passes (`className`, `autoComplete`, `readOnly`, `value` or `defaultValue`, handlers, `ref`) lands on the native input.
 * The component owns `role` (dropped), `aria-invalid` and `aria-describedby`, and restricts `type` to `INPUT_TYPES` (a caller's `aria-describedby` is kept and extended).
 */
export function Input({ label, hint, error, invalid = false, id, type, className, disabled, required, 'aria-describedby': describedBy, ref, ...rest }: InputProps) {
  const kind = INPUT_TYPES.find((t) => t === type) ?? 'text';
  const fieldId = useFieldId(id, 'Input');
  const hintId = `${fieldId}-hint`;
  const errorId = `${fieldId}-error`;
  const hasHint = isPresent(hint);
  const hasError = isPresent(error);
  const describedby = [describedBy, hasHint ? hintId : undefined, hasError ? errorId : undefined].filter((part): part is string => typeof part === 'string' && part !== '').join(' ');
  return (
    <div className={cx('ds-input', disabled === true && 'ds-input--disabled')}>
      <label className="ds-input__label" htmlFor={fieldId}>
        {label}
        {required === true ? (
          <span className="ds-input__required" aria-hidden="true">
            *
          </span>
        ) : null}
      </label>
      {hasHint ? (
        <p id={hintId} className="ds-input__hint">
          {hint}
        </p>
      ) : null}
      <input
        {...rest}
        ref={ref}
        id={fieldId}
        className={cx('ds-input__control', className)}
        disabled={disabled}
        required={required}
        type={kind}
        role={undefined}
        aria-invalid={invalid || hasError ? true : undefined}
        aria-describedby={describedby === '' ? undefined : describedby}
      />
      {hasError ? (
        <p id={errorId} className="ds-input__error" role="alert">
          {error}
        </p>
      ) : null}
    </div>
  );
}
