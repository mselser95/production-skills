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

/** A number is static text: only these caller attributes reach the DOM (plus lower-case `data-*`), and `title` only as a string and outside compact notation, where Num writes its own. No role, no aria-*, no tabIndex, no event handler, no style, no children, no markup injection. */
const ALLOWED = ['id', 'title', 'lang', 'dir'] as const;

type NumBase = Pick<ComponentPropsWithRef<'data'>, (typeof ALLOWED)[number] | 'className' | 'ref'> & {
  /** The number. NaN and the infinities do not format: they render the fallback. */
  value: number | bigint;
  /** A BCP 47 tag (`de-DE`). Default: the runtime's locale. */
  locale?: string;
  minimumFractionDigits?: number;
  maximumFractionDigits?: number;
  signDisplay?: NumSignDisplay;
  /** `compact` writes `1.2K`; the element then carries a `title` with the full standard-notation number, and a caller `title` is not accepted. */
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

const DATA_ATTRIBUTE = /^data-[a-z0-9_.:-]+$/;
/** The data-* names Num writes itself; a caller's is dropped and reported, so it cannot pose as the component's marker. */
export const RESERVED_DATA: readonly string[] = ['data-raw'];
/** Pinned to the props types' keys by test/batch4-components-readme.test.tsx. */
export const NUM_OWN_PROPS = ['value', 'locale', 'format', 'currency', 'unit', 'minimumFractionDigits', 'maximumFractionDigits', 'signDisplay', 'notation', 'className', 'ref'] as const;
const OWN: readonly string[] = NUM_OWN_PROPS;

/** The DOM props from an allowlist, whatever the types said (keys are matched case-sensitively, so `ID` and `Title` are not `id` and `title`). `titleIgnored`: a caller title met compact notation. `titleInvalid`: a caller title that is not a string. */
function domProps(props: Record<string, unknown>, compact: boolean): { kept: Record<string, unknown>; dropped: string[]; titleIgnored: boolean; titleInvalid: boolean } {
  const kept: Record<string, unknown> = {};
  const dropped: string[] = [];
  const reserved: string[] = [];
  let titleIgnored = false;
  let titleInvalid = false;
  for (const [key, value] of Object.entries(props)) {
    if (value === undefined || OWN.includes(key)) continue;
    if (key === 'title' && compact) titleIgnored = true;
    else if (key === 'title' && typeof value !== 'string') titleInvalid = true;
    else if (!RESERVED_DATA.includes(key) && (ALLOWED.some((a) => a === key) || DATA_ATTRIBUTE.test(key))) kept[key] = value;
    else if (RESERVED_DATA.includes(key)) reserved.push(key);
    else dropped.push(key);
  }
  return { kept, dropped: [...dropped, ...reserved], titleIgnored, titleInvalid };
}

type Formatted = { ok: true; text: string; full: string } | { ok: false; problem: string };

function formatNumber(props: NumProps): Formatted {
  const { value, locale, format = 'decimal', currency, unit, minimumFractionDigits, maximumFractionDigits, signDisplay, notation = 'standard' } = props;
  if (!canFormat(value)) return { ok: false, problem: `value must be a finite number or a bigint (got ${String(value)})` };
  try {
    const text = new Intl.NumberFormat(locale, { style: format, currency, unit, signDisplay, notation, minimumFractionDigits, maximumFractionDigits }).format(value);
    const full = notation === 'compact' ? new Intl.NumberFormat(locale, { style: format, currency, unit, signDisplay, maximumFractionDigits: 20 }).format(value) : text;
    return { ok: true, text, full };
  } catch (error) {
    return { ok: false, problem: `cannot format ${String(value)}: ${error instanceof Error ? error.message : String(error)}` };
  }
}

/**
 * A number for reading in tables and summaries: a `<data value="<String(value)>">` whose text is the number formatted by `Intl.NumberFormat`.
 * The text is the whole accessible content (no `aria-label`). With `notation="compact"` the element gets a `title` with the full
 * standard-notation number; a caller `title` is not accepted then. Digits are tabular (`font-variant-numeric`).
 * Only `id`, `title`, `lang`, `dir` and lower-case `data-*` reach the DOM; everything else is dropped at run time, whatever the types said.
 * It never throws. A value that is not a finite number or a bigint, a missing currency or unit, a bad locale, format, signDisplay, notation or digit options
 * render an en dash with the raw value in `data-raw` and no `value` attribute. Each instance reports ONCE in development (`useReportOnce`), naming what happened.
 */
export function Num(props: NumProps) {
  const { value, notation, className, ref } = props;
  const compact = notation === 'compact';
  const { kept, dropped, titleIgnored, titleInvalid } = domProps({ ...props }, compact);
  const result = formatNumber(props);
  const parts = [
    result.ok ? '' : `${result.problem}; an en dash is shown`,
    dropped.length > 0 ? `unsupported props dropped (${dropped.join(', ')})` : '',
    titleIgnored ? `title ignored in compact notation (${result.ok ? 'the element carries the full number' : 'the en dash carries no title'})` : '',
    titleInvalid ? 'title dropped (it must be a string)' : '',
  ].filter(Boolean);
  useReportOnce(parts.length === 0 ? undefined : `Num: ${parts.join('; ')}`);
  const classes = cx('ds-num', className);
  if (!result.ok) return <data {...kept} ref={ref} className={classes} data-raw={String(value)}>{FALLBACK_TEXT}</data>;
  return (
    <data {...kept} ref={ref} className={classes} value={String(value)} title={compact ? result.full : (typeof kept.title === 'string' ? kept.title : undefined)}>
      {result.text}
    </data>
  );
}
