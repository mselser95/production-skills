import { z } from 'zod';

// STRICT schemas: an unknown key is an error. Money and quantities are decimal STRINGS and stay strings (the format
// package formats them); ids and counts are safe integers; timestamps are ISO strings and stay strings.

/**
 * THE SHARED DECIMAL RULE with `@ds-scope/format` (its `parseDecimal`): an optional "-", an integer part with no leading
 * zero, an optional "." and at least one digit, ASCII only, AND at most MAX_DECIMAL_LENGTH characters (format's
 * `MAX_INPUT_LENGTH`: a longer string is `too-long` there). A string this schema accepts must be one format accepts, so
 * the two limits are one number in two files; `scripts/tests/web-api-client-selftest.sh` reads both and fails, naming
 * both places, when they differ.
 */
export const MAX_DECIMAL_LENGTH = 128;
export const DECIMAL_PATTERN = /^-?(0|[1-9][0-9]*)(\.[0-9]+)?$/;
export const CURRENCY_PATTERN = /^[A-Z]{3}$/;

export const DecimalString = z.string().max(MAX_DECIMAL_LENGTH).regex(DECIMAL_PATTERN);
export const CurrencyCode = z.string().regex(CURRENCY_PATTERN);
export const IsoTimestamp = z.iso.datetime();

export const AccountSchema = z.strictObject({
  id: z.int().positive(),
  displayName: z.string().min(1).max(200),
  balance: z.strictObject({
    amount: DecimalString,
    currency: CurrencyCode,
  }),
  updatedAt: IsoTimestamp,
});
export type Account = z.output<typeof AccountSchema>;
