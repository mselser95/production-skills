// What leaves src/schemas/ for the rest of the package: WHOLE-RESOURCE schemas (`...Schema`), the `pageOf` envelope
// factory and the types. Leaf schemas (DecimalString, CurrencyCode, IsoTimestamp) and the constants stay in their schema
// file: another file reaches a schema only by one of these names, as written here (test/guard.test.ts, rules R1-R3).
export { AccountSchema } from './account.ts';
export type { Account } from './account.ts';
export { AccountPageSchema, pageOf } from './page.ts';
export type { AccountPage, PageOf } from './page.ts';
export { StatementSchema } from './statement.ts';
export type { Statement } from './statement.ts';
