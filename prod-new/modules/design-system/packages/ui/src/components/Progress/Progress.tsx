import type { ComponentPropsWithRef, ReactElement } from 'react';
import { useReportOnce } from '../../internal/devReport.ts';
import { cx } from '../../internal/cx.ts';
import { useUnnamedReport } from '../../internal/name.ts';
import type { NamedByAttribute } from '../../internal/name.ts';
import './Progress.css';

/** The `max` used when the caller gives none, or one that is not a finite number above zero. */
export const PROGRESS_DEFAULT_MAX = 100;

/** The span between nothing done and `max`. A `max` that is not a finite number above zero (NaN, 0, negative, Infinity) is the default. */
function readMax(max: number | undefined): number {
  return typeof max === 'number' && Number.isFinite(max) && max > 0 ? max : PROGRESS_DEFAULT_MAX;
}

/** The value to draw, clamped into `0..max`; `undefined` (indeterminate) when the caller gave none, `null`, or a value that is not a finite number. */
function readValue(value: number | null | undefined, max: number): number | undefined {
  if (typeof value !== 'number' || !Number.isFinite(value)) return undefined;
  return Math.min(Math.max(value, 0), max);
}

export type ProgressProps<L extends string = string> = Omit<ComponentPropsWithRef<'progress'>, 'role' | 'children' | 'value' | 'max' | 'aria-valuenow' | 'aria-valuemin' | 'aria-valuemax' | 'aria-label' | 'aria-labelledby'> &
  NamedByAttribute<L> & {
    /** Work done, `0..max`. Clamped into that range. Omit it (or pass `null`, `NaN`, a non-finite number) for INDETERMINATE: the length of the work is not known, no value is written. */
    value?: number | null | undefined;
    /** The value that means done. Default 100; a `max` that is not a finite number above zero is the default. */
    max?: number;
    /** A human reading of the value ("3 of 10 files"), for when the percentage is not what a person should hear. Determinate use only. */
    'aria-valuetext'?: string;
  };

/**
 * A progress bar: the native `<progress>`, whose implicit role is `progressbar` and whose `value` and `max` are exposed to assistive
 * technology as `aria-valuenow` and `aria-valuemax` (the minimum is always 0) without any ARIA written here. With no value it is
 * indeterminate: no `value` attribute, so a screen reader reports no figure; the animation is turned off under
 * `prefers-reduced-motion`. The accessible name is `aria-label` or `aria-labelledby` and the types require one; a name that is blank
 * at run time still renders and is reported once in development. The component owns `role`, `value`, `max` and the `aria-value*`
 * attributes other than `aria-valuetext`; it is not focusable and not interactive.
 */
export function Progress<L extends string = string>(props: ProgressProps<L>): ReactElement;
export function Progress({ value, max, className, ref, 'aria-valuetext': valueText, ...rest }: ProgressProps & { 'aria-label'?: string; 'aria-labelledby'?: string }) {
  useUnnamedReport('Progress', { 'aria-label': rest['aria-label'], 'aria-labelledby': rest['aria-labelledby'] }, true);
  const top = readMax(max);
  useReportOnce(max !== undefined && top !== max ? `Progress: max=${String(max)} is not a finite number above 0, so ${String(PROGRESS_DEFAULT_MAX)} is used.` : undefined);
  const done = readValue(value, top);
  const determinate = done !== undefined;
  return (
    <progress
      {...rest}
      role={undefined}
      aria-valuenow={undefined}
      aria-valuemin={undefined}
      aria-valuemax={undefined}
      aria-valuetext={determinate ? valueText : undefined}
      ref={ref}
      max={top}
      value={done}
      className={cx('ds-progress', determinate ? 'ds-progress--determinate' : 'ds-progress--indeterminate', className)}
    />
  );
}
