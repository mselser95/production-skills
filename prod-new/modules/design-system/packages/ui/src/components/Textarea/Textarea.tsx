import type { ComponentPropsWithRef, ReactNode } from 'react';
import { cx } from '../../internal/cx.ts';
import { useFieldId } from '../../internal/fieldId.ts';
import { isPresent } from '../../internal/present.ts';
import './Textarea.css';

/** Visible lines when a caller passes no `rows`. The HTML standard's own default is 2; three shows that a field takes more than one line. */
export const TEXTAREA_DEFAULT_ROWS = 3;

export interface TextareaProps extends Omit<ComponentPropsWithRef<'textarea'>, 'role' | 'children'> {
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
 * A native `<textarea>` with a programmatically associated `<label>`, optional hint and error. Everything else a caller passes
 * (`className`, `rows`, `autoComplete`, `readOnly`, `value` or `defaultValue`, handlers, `ref`) lands on the native element.
 * The component owns `role` (dropped), `aria-invalid` and `aria-describedby` (a caller's `aria-describedby` is kept and extended).
 */
export function Textarea({ label, hint, error, invalid = false, id, className, disabled, required, rows = TEXTAREA_DEFAULT_ROWS, 'aria-describedby': describedBy, ref, ...rest }: TextareaProps) {
  const fieldId = useFieldId(id, 'Textarea');
  const hintId = `${fieldId}-hint`;
  const errorId = `${fieldId}-error`;
  const hasHint = isPresent(hint);
  const hasError = isPresent(error);
  const describedby = [describedBy, hasHint ? hintId : undefined, hasError ? errorId : undefined].filter((part): part is string => typeof part === 'string' && part !== '').join(' ');
  return (
    <div className={cx('ds-textarea', disabled === true && 'ds-textarea--disabled')}>
      <label className="ds-textarea__label" htmlFor={fieldId}>
        {label}
        {required === true ? (
          <span className="ds-textarea__required" aria-hidden="true">
            *
          </span>
        ) : null}
      </label>
      {hasHint ? (
        <p id={hintId} className="ds-textarea__hint">
          {hint}
        </p>
      ) : null}
      <textarea
        {...rest}
        ref={ref}
        id={fieldId}
        className={cx('ds-textarea__control', className)}
        disabled={disabled}
        required={required}
        rows={rows}
        role={undefined}
        aria-invalid={invalid || hasError ? true : undefined}
        aria-describedby={describedby === '' ? undefined : describedby}
      />
      {hasError ? (
        <p id={errorId} className="ds-textarea__error" role="alert">
          {error}
        </p>
      ) : null}
    </div>
  );
}
