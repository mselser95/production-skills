import { z } from 'zod';
import { AccountSchema } from './account.ts';

// A list envelope with cursor pagination. `nextCursor` is null on the last page: the one nullable field. Two
// cross-field checks: a page never holds more items than its `limit`, and `total` (the count over ALL pages) is never
// below the items on this one. Each reports a path and a code (`other`) and no value.

export function pageOf<T extends z.ZodType>(item: T) {
  return z.strictObject({
    items: z.array(item),
    page: z.strictObject({
      limit: z.int().positive(),
      total: z.int().nonnegative(),
      nextCursor: z.string().min(1).nullable(),
    }),
  }).superRefine((envelope, ctx) => {
    if (envelope.items.length > envelope.page.limit) ctx.addIssue({ code: 'custom', path: ['page', 'limit'], message: 'items exceed limit' });
    if (envelope.items.length > envelope.page.total) ctx.addIssue({ code: 'custom', path: ['page', 'total'], message: 'total below items' });
  });
}

export const AccountPageSchema = pageOf(AccountSchema);

/**
 * The type of what `pageOf(<item schema>)` returns, for the signature of a list endpoint: `Promise<ParseResult<PageOf<Account>>>`.
 * test/endpoints.test.ts proves it is the same type as the schema's output (`AccountPage`), so it cannot drift from `pageOf`.
 */
export interface PageOf<T> {
  items: Array<T>;
  page: { limit: number; total: number; nextCursor: string | null };
}

export interface FactoryExample {
  readonly factory: (item: z.ZodType) => z.ZodType;
  readonly example: z.ZodType;
}

/**
 * Every factory this directory exports, with an example argument: test/schema-walk.test.ts applies each to its example and
 * walks the result. An exported function that is not listed here is a problem for the walk (not a schema, not a factory).
 */
export const FACTORY_EXAMPLES: ReadonlyArray<FactoryExample> = [
  { factory: pageOf, example: AccountSchema },
];
export type AccountPage = z.output<typeof AccountPageSchema>;
