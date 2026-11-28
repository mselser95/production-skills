// provenance: candidate; ttl: 2027-06-30; subject: EVERY option of EVERY public formatter is checked: a wrong value is a typed error, undefined is the default
import { describe, expect, it } from 'vitest';
import { formatCalendarDate, formatDate, formatDecimal, formatMoney, formatNum, formatPercent } from '../src/index.ts';
import type { CalendarDateOptions, DateOptions, DecimalOptions, FormatResult, MoneyOptions, NumOptions, FractionOptions } from '../src/index.ts';

// One row per option: values that must be ACCEPTED (the first differs from the default where the type allows), the
// default as written out (when it is one constant), and the error a wrong value gives. `Table<O>` demands a row for
// every key of the options type: adding an option without a row fails `tsc` (the compile-time coverage check).
interface Row {
  readonly valid: readonly unknown[];
  readonly defaultValue?: unknown;
  readonly wrong: 'bad-options' | 'bad-locale' | 'bad-time-zone';
}
type Table<O> = { readonly [K in keyof Required<O>]: Row };

const LOCALE: Row = { valid: ['de-DE', 'en-US'], wrong: 'bad-locale' };
const DIGITS = (d: unknown): Row => ({ valid: [0, 1, 2, 4, 7], defaultValue: d, wrong: 'bad-options' });
const ROUNDING: Row = { valid: ['half-even', 'trunc', 'half-up'], defaultValue: 'half-up', wrong: 'bad-options' };
const SIGN: Row = { valid: ['always', 'auto'], defaultValue: 'auto', wrong: 'bad-options' };
const STYLE: Row = { valid: ['short', 'long', 'full', 'medium'], defaultValue: 'medium', wrong: 'bad-options' };

const fraction: Table<FractionOptions> = { locale: LOCALE, minFractionDigits: DIGITS(0), maxFractionDigits: DIGITS(undefined), rounding: ROUNDING, signDisplay: SIGN };
const decimal: Table<DecimalOptions> = { ...fraction, maxFractionDigits: DIGITS(3), grouping: { valid: [false, true], defaultValue: true, wrong: 'bad-options' } };
const percent: Table<FractionOptions> = { ...fraction, maxFractionDigits: DIGITS(2) };
const num: Table<NumOptions> = { locale: LOCALE, signDisplay: SIGN, grouping: decimal.grouping };
const money: Table<MoneyOptions> = { locale: LOCALE, rounding: ROUNDING, signDisplay: SIGN, currencyDisplay: { valid: ['code', 'narrowSymbol', 'symbol'], defaultValue: 'symbol', wrong: 'bad-options' } };
const date: Table<DateOptions> = { locale: LOCALE, timeZone: { valid: ['UTC', 'Asia/Kolkata'], wrong: 'bad-time-zone' }, dateStyle: { ...STYLE, valid: [...STYLE.valid, 'none'] }, timeStyle: { ...STYLE, valid: [...STYLE.valid, 'none'] } };
const calendar: Table<CalendarDateOptions> = { locale: LOCALE, dateStyle: STYLE };

interface Subject {
  readonly name: string;
  readonly table: Readonly<Record<string, Row>>;
  readonly base: Readonly<Record<string, unknown>>;
  readonly run: (options: Record<string, unknown>) => FormatResult;
}
const subjects: readonly Subject[] = [
  { name: 'formatDecimal', table: decimal, base: { locale: 'en-US' }, run: (o) => formatDecimal('1234567.8915', o as never) },
  { name: 'formatNum', table: num, base: { locale: 'en-US' }, run: (o) => formatNum(1234567, o as never) },
  { name: 'formatPercent', table: percent, base: { locale: 'en-US' }, run: (o) => formatPercent('0.123456', o as never) },
  { name: 'formatMoney', table: money, base: { locale: 'en-US' }, run: (o) => formatMoney('1234.5678', 'USD', o as never) },
  { name: 'formatDate', table: date, base: { locale: 'en-US', timeZone: 'UTC' }, run: (o) => formatDate('2024-03-05T12:34:56Z', o as never) },
  { name: 'formatCalendarDate', table: calendar, base: { locale: 'en-US' }, run: (o) => formatCalendarDate('2024-03-05', o as never) },
];

// the wrong-typed pool: a string for a boolean, a number for a string, null, an object, an array, the other booleans
const POOL: readonly unknown[] = ['wrong', 'false', 'nope!', '', 7, 1, 0, -1, 2.5, null, {}, [], ['a'], true, false, () => 1];
const acceptsValue = (row: Row, v: unknown): boolean => row.valid.some((a) => Object.is(a, v));
const withKey = (base: Readonly<Record<string, unknown>>, key: string, v: unknown): Record<string, unknown> => ({ ...base, [key]: v });
const without = (base: Readonly<Record<string, unknown>>, key: string): Record<string, unknown> => Object.fromEntries(Object.entries(base).filter(([k]) => k !== key));

describe.each(subjects)('$name: every option is checked', (s) => {
  const rows = Object.entries(s.table);
  it('the table has a row per option, and the control call is ok', () => {
    expect(rows.length).toBeGreaterThanOrEqual(2);
    expect(s.run({ ...s.base }).ok).toBe(true);
  });
  it.each(rows)('%s: each valid value is accepted (ok), the wrong-typed pool gives the typed error, never a coerced result', (key, row) => {
    for (const v of row.valid) expect(s.run(withKey(s.base, key, v)).ok, `${key}=${String(v)}`).toBe(true);
    let tried = 0;
    for (const v of POOL) {
      if (acceptsValue(row, v)) continue;
      tried++;
      // `key` is the ONLY thing that differs from a call that is ok: a refusal is that option's
      expect(s.run(withKey(s.base, key, v)), `${key}=${typeof v === 'object' ? JSON.stringify(v) : String(v)}`).toEqual({ ok: false, reason: row.wrong });
    }
    expect(tried).toBeGreaterThanOrEqual(10);
  });
  it.each(rows)('%s: undefined (or absent) is the default, written out where it is one constant', (key, row) => {
    const omitted = s.run(without(s.base, key));
    if (key === 'locale' || key === 'timeZone') {
      expect(omitted).toEqual({ ok: false, reason: row.wrong }); // required: absent is its own typed error, undefined too
      expect(s.run(withKey(s.base, key, undefined))).toEqual(omitted);
      return;
    }
    expect(omitted.ok).toBe(true);
    expect(s.run(withKey(s.base, key, undefined))).toEqual(omitted);
    if (row.defaultValue !== undefined) expect(s.run(withKey(s.base, key, row.defaultValue))).toEqual(omitted);
  });
});

describe('the coverage is real', () => {
  it('an option the table does not list is an unknown key (bad-options), so a table row cannot hide an unchecked option', () => {
    for (const s of subjects) expect(s.run(withKey(s.base, 'notAnOption', 1)), s.name).toEqual({ ok: false, reason: 'bad-options' });
  });
});
