// Shared result and option types. A formatter returns a FormatResult: the text exists ONLY on the ok branch, so a
// caller cannot display an invalid value by forgetting a check; `orPlaceholder` is the one way to turn a result into
// a string for the screen, and it renders PLACEHOLDER for a failure, never a blank and never a guessed number.

/** What the UI shows for a value that failed to format ("unexpected data"); an em dash, never an empty string. */
export const PLACEHOLDER = '\u2014';

/** Longest accepted input string, in UTF-16 units. 30 integer digits + 18 fraction digits + sign + point is 50; the
 * limit leaves room and keeps every code path bounded (a 10 000 digit string is `too-long`, not a slow loop). */
export const MAX_INPUT_LENGTH = 128;

/** Most fraction digits a caller may ask for. */
export const MAX_FRACTION_DIGITS = 36;

export type FormatError =
  | 'empty'
  | 'too-long'
  | 'not-a-decimal'
  | 'not-an-integer'
  | 'bad-locale'
  | 'bad-options'
  | 'bad-currency'
  | 'bad-instant'
  | 'bad-date'
  | 'bad-time-zone';

export type FormatResult =
  | { readonly ok: true; readonly text: string }
  | { readonly ok: false; readonly reason: FormatError };

export const okText = (text: string): FormatResult => ({ ok: true, text });
export const failWith = (reason: FormatError): FormatResult => ({ ok: false, reason });

/** The string to put on the screen: the text when ok, else the placeholder. */
export function orPlaceholder(result: FormatResult, placeholder: string = PLACEHOLDER): string {
  try {
    if (typeof result === 'object' && result !== null && result.ok === true && typeof result.text === 'string') return result.text;
  } catch {
    // a hostile object (a getter that throws) is not a result: fall through to the placeholder
  }
  return typeof placeholder === 'string' ? placeholder : PLACEHOLDER;
}

/** A check of ONE option value (it is never called for an absent, `undefined`, option). */
export type Check = (v: unknown) => boolean;

/** For an option whose wrong value is reported by a LATER, more specific check (`bad-locale`, `bad-time-zone`). */
export const checkedLater: Check = () => true;
export const isBoolean: Check = (v) => typeof v === 'boolean';
/** A string equal to one of `allowed`. */
export const oneOf = (allowed: readonly string[]): Check => (v) => typeof v === 'string' && allowed.includes(v);
/** An integer from 0 to MAX_FRACTION_DIGITS. */
export const isDigits: Check = (v) => typeof v === 'number' && Number.isInteger(v) && v >= 0 && v <= MAX_FRACTION_DIGITS;

/**
 * A snapshot of the options a formatter reads: each key is read ONCE, inside a try, so a getter that throws (or a
 * revoked Proxy) makes the call `bad-options` instead of throwing at render time. A key the function does not know
 * (a typo such as `maximumFractionDigit`) is `bad-options` too, so a mistyped own enumerable option can never be ignored silently.
 * `checks` has one entry per option of T (the type forces it): a PRESENT value (anything but `undefined`, so `null` too) that
 * fails its check is `bad-options`, so a wrong option is never read as the default. The only exceptions are `locale` and
 * `timeZone`, whose wrong value is `bad-locale` / `bad-time-zone` from a later check (`checkedLater`).
 * Options are a plain record: a known name is read ONLY when it is an OWN property (enumerable or not); an inherited one
 * is treated as absent.
 * `undefined` = not a plain options object (null, a primitive, an array), unreadable, carrying an unknown key, or a wrong value.
 */
export function readOptions<T>(options: unknown, checks: Readonly<Record<Extract<keyof T, string>, Check>>): T | undefined {
  try {
    if (typeof options !== 'object' || options === null || Array.isArray(options)) return undefined;
    const table: Readonly<Record<string, Check>> = checks;
    const keys = Object.keys(table);
    if (Object.keys(options).some((k) => !keys.includes(k))) return undefined;
    const out: Record<string, unknown> = {};
    for (const [k, check] of Object.entries(table)) {
      const v = (options as Record<string, unknown>)[k]; // read first: a hostile accessor or Proxy `get` is `bad-options`
      if (v === undefined || !Object.prototype.hasOwnProperty.call(options, k)) continue;
      if (!check(v)) return undefined;
      out[k] = v;
    }
    return out as T;
  } catch {
    return undefined;
  }
}

/** How a discarded digit string rounds. `half-up` = half away from zero (the Intl default, `halfExpand`);
 * `half-even` = ties to the even digit; `trunc` = toward zero. All three act on the magnitude. */
export type RoundingMode = 'half-up' | 'half-even' | 'trunc';

/** `auto`: a minus sign for a negative value that is non-zero after rounding. `always`: also a plus sign for a
 * positive one. Zero (after rounding) never carries a sign. */
export type SignDisplay = 'auto' | 'always';
