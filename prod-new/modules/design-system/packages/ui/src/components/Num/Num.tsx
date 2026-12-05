import type { ComponentPropsWithRef } from 'react';
import { cx } from '../../internal/cx.ts';
import { useReportOnce } from '../../internal/devReport.ts';
import './Num.css';

export const NUM_FORMATS = ['decimal', 'percent', 'currency', 'unit'] as const;
export type NumFormat = (typeof NUM_FORMATS)[number];
export const NUM_NOTATIONS = ['standard', 'compact'] as const;
export type NumNotation = (typeof NUM_NOTATIONS)[number];
export const NUM_SIGN_DISPLAYS = ['auto', 'always', 'exceptZero', 'never', 'negative'] as const;
export type NumSignDisplay = (typeof NUM_SIGN_DISPLAYS)[number];

/** What a value that cannot be formatted shows: an en dash. The raw value goes to `data-raw`. */
const FALLBACK_TEXT = '–';

/** The `<data>` element's own `value` (the machine value, written by the component) and `children` (the text is the formatted number) are not props; `value` is the number. */
type NumBase = Omit<ComponentPropsWithRef<'data'>, 'children' | 'value' | 'style'> & {
  /** The number. NaN and the infinities do not format: they render the fallback. */
  value: number | bigint;
  /** A BCP 47 tag (`de-DE`). Default: the runtime's locale. */
  locale?: string;
  minimumFractionDigits?: number;
  maximumFractionDigits?: number;
  signDisplay?: NumSignDisplay;
  /** `compact` writes `1.2K`; the element then carries a `title` with the full standard-notation number. */
  notation?: NumNotation;
};

/** `format` is Intl.NumberFormat's `style` option, renamed so it does not shadow React's inline-CSS `style`. `currency` is required with the currency format and `unit` with the unit format, and neither is allowed with another format. */
type NumKind =
  | { format?: 'decimal' | 'percent'; currency?: undefined; unit?: undefined }
  | { format: 'currency'; currency: string; unit?: undefined }
  | { format: 'unit'; unit: string; currency?: undefined };
export type NumProps = NumBase & NumKind;

/** The runtime check, apart from the types: a plain-JS caller can pass NaN, a string or no currency. */
function canFormat(value: unknown): boolean {
  return typeof value === 'bigint' || Number.isFinite(value);
}

type Formatted = { ok: true; text: string; full: string } | { ok: false; problem: string };

function formatNumber(props: NumProps): Formatted {
  const { value, locale, format = 'decimal', currency, unit, minimumFractionDigits, maximumFractionDigits, signDisplay, notation = 'standard' } = props;
  if (!canFormat(value)) return { ok: false, problem: `value must be a finite number or a bigint (got ${String(value)})` };
  try {
    const shared: Intl.NumberFormatOptions = { style: format, currency, unit, signDisplay };
    const text = new Intl.NumberFormat(locale, { ...shared, notation, minimumFractionDigits, maximumFractionDigits }).format(value);
    const full = notation === 'compact' ? new Intl.NumberFormat(locale, { ...shared, maximumFractionDigits: 20 }).format(value) : text;
    return { ok: true, text, full };
  } catch (error) {
    return { ok: false, problem: `cannot format ${String(value)}: ${error instanceof Error ? error.message : String(error)}` };
  }
}

/**
 * A number for reading in tables and summaries: a `<data value="<String(value)>">` whose text is the number formatted by `Intl.NumberFormat`.
 * The text is the whole accessible content (no `aria-label`). With `notation="compact"` the element gets a `title` with the full
 * standard-notation number, written after the rest props. Digits are tabular (`font-variant-numeric`).
 * It never throws. NaN, an infinity, a missing currency or unit, a bad locale or bad digit options render an en dash with the raw value in
 * `data-raw` and no `value` attribute, and report ONCE in development (`useReportOnce`). `value` and `children` are owned.
 */
export function Num(props: NumProps) {
  const { value, locale: _locale, format: _format, currency: _currency, unit: _unit, minimumFractionDigits: _min, maximumFractionDigits: _max, signDisplay: _sign, notation, className, ref, ...rest } = props;
  const result = formatNumber(props);
  useReportOnce(result.ok ? undefined : `Num: ${result.problem}; an en dash is shown`);
  const classes = cx('ds-num', className);
  if (!result.ok) return <data {...rest} ref={ref} className={classes} data-raw={String(value)}>{FALLBACK_TEXT}</data>;
  return (
    <data {...rest} ref={ref} className={classes} value={String(value)} title={notation === 'compact' ? result.full : rest.title}>
      {result.text}
    </data>
  );
}
