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
export type AccountPage = z.output<typeof AccountPageSchema>;
