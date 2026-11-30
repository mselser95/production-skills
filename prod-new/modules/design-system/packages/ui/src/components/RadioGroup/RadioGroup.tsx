import { createContext, useCallback, useContext, useEffect, useId, useLayoutEffect, useRef, useState } from 'react';
import type { ChangeEvent, ComponentPropsWithRef, ReactElement, ReactNode } from 'react';
import { cx } from '../../internal/cx.ts';
import { isProduction } from '../../internal/devReport.ts';
import { useUnnamedReport } from '../../internal/name.ts';
import type { Named } from '../../internal/name.ts';
import { isPresent } from '../../internal/present.ts';
import './RadioGroup.css';

/** The two layouts of the options: stacked on the block axis (default), or in a row that wraps. */
export const RADIO_GROUP_ORIENTATIONS = ['block', 'inline'] as const;
export type RadioGroupOrientation = (typeof RADIO_GROUP_ORIENTATIONS)[number];

/**
 * What a group tells its options: the shared `name`, the selection it owns (`value` when controlled, `selected` when not: the group's own
 * state, seeded from `defaultValue` and moved by every change, so an option that unmounts and mounts again cannot take the choice back; a form reset puts it back to `defaultValue`; `defaultValue` also rides in the context so each option can keep its platform default checkedness equal to it),
 * `required` and the change handler.
 */
interface GroupState {
  readonly name: string;
  readonly value: string | undefined;
  readonly selected: string | undefined;
  readonly defaultValue: string | undefined;
  readonly required: boolean;
  readonly form: string | undefined;
  readonly onChange: ((event: ChangeEvent<HTMLInputElement>) => void) | undefined;
}

const GroupContext = createContext<GroupState | null>(null);

export interface RadioGroupProps
  extends Omit<ComponentPropsWithRef<'fieldset'>, 'role' | 'children' | 'onChange' | 'defaultValue' | 'name' | 'aria-label' | 'aria-labelledby' | 'aria-invalid'> {
  /** The group's accessible name, drawn as its `<legend>`. Required: a radio group with no group label is the common failure. */
  legend: ReactNode;
  /** The `Radio` options. */
  children: ReactNode;
  /** The `name` every option shares (that is what makes them one choice). Generated when omitted, so two groups never merge. */
  name?: string;
  /** The selected option's value, CONTROLLED: give `onChange` too. Use `''` for "nothing selected". */
  value?: string;
  /** The initially selected option's value, UNCONTROLLED. */
  defaultValue?: string;
  /** Called with the native change event of the option that became selected; its `target.value` is the new value. */
  onChange?: (event: ChangeEvent<HTMLInputElement>) => void;
  /** Help text under the legend, tied to the group with `aria-describedby`. */
  hint?: ReactNode;
  /**
   * Error message under the options. Its presence marks the group invalid (`aria-invalid`) and ties the message to the group with
   * `aria-describedby`; it sits in a `role="alert"` element, so it is announced when it appears and focus stays where it was.
   */
  error?: ReactNode;
  /** One answer is needed: written as `required` on every option (the browser's constraint validation takes any one as enough) and marked in the legend. */
  required?: boolean;
  /** `block` (default) stacks the options; `inline` lays them in a row that wraps. Anything else (a cast) falls back to `block`. */
  orientation?: RadioGroupOrientation;
}

/**
 * A `<fieldset role="radiogroup">` whose `<legend>` is the group's name, holding native `<input type="radio">` options that share
 * one `name`. The arrow keys, the roving focus and the single selection are the browser's: the component adds no key handler and
 * no `tabindex`. `disabled` goes on the fieldset, which disables every option natively. The component owns `role`, `aria-invalid`
 * and `aria-describedby` (a caller's `aria-describedby` is kept and extended); the caller's other props land on the fieldset.
 */
export function RadioGroup({ legend, children, name, value, defaultValue, onChange, hint, error, required = false, orientation, className, form, 'aria-describedby': describedBy, ref, ...rest }: RadioGroupProps) {
  const generated = useId();
  const fieldsetRef = useRef<HTMLFieldSetElement | null>(null);
  const attachRef = useCallback(
    (node: HTMLFieldSetElement | null) => {
      fieldsetRef.current = node;
      const callerCleanup = typeof ref === 'function' ? ref(node) : undefined;
      if (typeof ref === 'object' && ref !== null) ref.current = node;
      return () => {
        fieldsetRef.current = null;
        if (typeof callerCleanup === 'function') callerCleanup();
        else if (typeof ref === 'function') ref(null);
        else if (typeof ref === 'object' && ref !== null) ref.current = null;
      };
    },
    [ref],
  );
  const groupName = name !== undefined && name !== '' ? name : generated;
  const [selected, setSelected] = useState<string | undefined>(defaultValue);
  const controlled = value !== undefined;
  // While controlled the group's own state FOLLOWS the controlled value (React's "adjust state while rendering" pattern, no effect and no extra
  // paint), so a group that becomes uncontrolled keeps the LAST controlled value as its selection, never a stale older one.
  if (controlled && selected !== value) setSelected(value);
  // Switching between controlled and uncontrolled mid-life is reported once per direction in development (same convention as `useUnnamedReport`:
  // `console.error`, never throws, silent in production, one per instance under StrictMode too because the refs outlive its simulated remount).
  const wasControlled = useRef(controlled);
  const switchReported = useRef({ toUncontrolled: false, toControlled: false });
  useEffect(() => {
    if (wasControlled.current === controlled) return;
    const direction = controlled ? 'toControlled' : 'toUncontrolled';
    wasControlled.current = controlled;
    if (switchReported.current[direction] || isProduction()) return;
    switchReported.current[direction] = true;
    console.error(
      controlled
        ? 'RadioGroup changed from uncontrolled to controlled: `value` was undefined and is now set. Decide between `value` and `defaultValue` for the life of the group.'
        : 'RadioGroup changed from controlled to uncontrolled: `value` was set and is now undefined. The group keeps its last controlled value as its selection. Use `value=""` for "nothing selected" instead of undefined.',
    );
  }, [controlled]);
  // A native form reset puts every radio back to its DEFAULT checkedness. Each uncontrolled `Radio` keeps that default equal to the group's
  // `defaultValue` (see `Radio`), so the NATIVE reset is already right, synchronously: a `FormData` read right after `form.reset()` is correct.
  // This listener only brings the group's React STATE back in line with what the DOM now shows (state := defaultValue). The form owner is
  // the fieldset's `.form` (the platform's rule, `form=` included; the group hands the same `form` to its options so they share it).
  // `reset` fires BEFORE the controls are reset and can be cancelled by any later listener, so the state decision waits one task: a cancelled
  // reset leaves the selection alone. NOT TESTABLE here: replacing that timer by a microtask stays green in this test DOM (it runs no
  // microtasks between the listeners of a script-dispatched event), so nothing pins "one task, not a microtask"; the reasoning above is the only guard.
  useEffect(() => {
    const owner = fieldsetRef.current?.form;
    if (controlled || !owner) return undefined;
    let timer: ReturnType<typeof setTimeout> | undefined;
    const onReset = (event: Event): void => {
      clearTimeout(timer);
      timer = setTimeout(() => {
        if (!event.defaultPrevented) setSelected(defaultValue);
      }, 0);
    };
    owner.addEventListener('reset', onReset);
    return () => {
      owner.removeEventListener('reset', onReset);
      clearTimeout(timer);
    };
  }, [controlled, form, defaultValue]);
  const hintId = `${generated}-hint`;
  const errorId = `${generated}-error`;
  const hasHint = isPresent(hint);
  const hasError = isPresent(error);
  const describedby = [describedBy, hasHint ? hintId : undefined, hasError ? errorId : undefined].filter((part): part is string => typeof part === 'string' && part !== '').join(' ');
  const layout = RADIO_GROUP_ORIENTATIONS.find((o) => o === orientation) ?? 'block';
  const handleChange = (event: ChangeEvent<HTMLInputElement>): void => {
    if (value === undefined) setSelected(event.target.value);
    onChange?.(event);
  };
  const state: GroupState = { name: groupName, value, selected, defaultValue, required, form, onChange: handleChange };
  return (
    <fieldset
      {...rest}
      ref={attachRef}
      form={form}
      className={cx('ds-radio-group', `ds-radio-group--${layout}`, className)}
      role="radiogroup"
      aria-invalid={hasError ? true : undefined}
      aria-describedby={describedby === '' ? undefined : describedby}
    >
      <legend className="ds-radio-group__legend">
        {legend}
        {required ? (
          <span className="ds-radio-group__required" aria-hidden="true">
            *
          </span>
        ) : null}
      </legend>
      {hasHint ? (
        <p id={hintId} className="ds-radio-group__hint">
          {hint}
        </p>
      ) : null}
      <GroupContext value={state}>
        <div className="ds-radio-group__list">{children}</div>
      </GroupContext>
      {hasError ? (
        <p id={errorId} className="ds-radio-group__error" role="alert">
          {error}
        </p>
      ) : null}
    </fieldset>
  );
}

export type RadioProps<L extends string = string> = Omit<ComponentPropsWithRef<'input'>, 'type' | 'role' | 'children' | 'name' | 'checked' | 'defaultChecked' | 'required' | 'value' | 'defaultValue' | 'aria-invalid' | 'aria-required'> &
  Named<L> & {
    /** The value this option stands for: what the group's `value` is compared with and what a form submits. Required. */
    value: string;
    children?: ReactNode;
  };

/**
 * One option of a `RadioGroup`: a native `<input type="radio">` inside its `<label>` (the label text is part of the click target and
 * the accessible name; with no children the types require `aria-label` or `aria-labelledby`). The group owns `name`, `required`
 * and the selection; the component owns `type`, `role`, `aria-invalid` and `aria-required` (those two belong to the group). `disabled` is the option's own, and a disabled group disables it anyway. With no content and no non-blank name (a `string` that is empty at run time) it still renders, and reports once in development.
 */
export function Radio<L extends string = string>(props: RadioProps<L>): ReactElement;
export function Radio({ className, children, onChange, value, ref, ...rest }: RadioProps): ReactElement {
  useUnnamedReport('Radio', { children, 'aria-label': rest['aria-label'], 'aria-labelledby': rest['aria-labelledby'] });
  const group = useContext(GroupContext);
  const labelRef = useRef<HTMLLabelElement | null>(null);
  const groupDefault = group?.defaultValue;
  const inGroup = group !== null;
  const groupControlled = group?.value !== undefined;
  // Keep the platform's DEFAULT checkedness of this radio equal to the group's default, so a native form reset (which restores it) is right at
  // once, however and whenever this option mounted: React writes `defaultChecked` only when the radio mounts, so a default that arrives later, or
  // an option mounted after the user chose, would otherwise reset to a stale default. Setting the `defaultChecked` PROPERTY sets the `checked`
  // content attribute and changes the CURRENT checkedness only while the radio's dirty-checkedness flag is false; React's `checked` assignment
  // (every option of a group gets a `checked` prop) sets that flag, so the current selection is untouched (tested). A controlled group is left
  // alone: a reset does nothing there and the caller's `value` is the only truth. A layout effect, so it lands before paint and before any event.
  useLayoutEffect(() => {
    if (!inGroup || groupControlled) return;
    const input = labelRef.current?.querySelector('input');
    if (input) input.defaultChecked = groupDefault === value;
  }, [inGroup, groupControlled, groupDefault, value]);
  const handleChange = (event: ChangeEvent<HTMLInputElement>): void => {
    onChange?.(event);
    group?.onChange?.(event);
  };
  const selection = group === null ? {} : group.value !== undefined ? { checked: group.value === value } : { checked: group.selected === value };
  return (
    <label ref={labelRef} className={cx('ds-radio-group__option', rest.disabled === true && 'ds-radio-group__option--disabled')}>
      <input
        {...rest}
        ref={ref}
        className={cx('ds-radio-group__control', className)}
        value={value}
        onChange={handleChange}
        {...selection}
        {...(group?.form === undefined ? {} : { form: group.form })}
        name={group?.name}
        required={group?.required}
        aria-invalid={undefined}
        aria-required={undefined}
        type="radio"
        role={undefined}
      />
      {isPresent(children) ? <span className="ds-radio-group__label">{children}</span> : null}
    </label>
  );
}
