import { z } from 'zod';

// STRICT schemas: an unknown key is an error. Money and quantities are decimal STRINGS and stay strings (the format
// package formats them); ids and counts are safe integers; timestamps are ISO strings and stay strings.

export const DECIMAL_PATTERN = /^-?(0|[1-9][0-9]*)(\.[0-9]+)?$/;
export const CURRENCY_PATTERN = /^[A-Z]{3}$/;

export const DecimalString = z.string().regex(DECIMAL_PATTERN);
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
