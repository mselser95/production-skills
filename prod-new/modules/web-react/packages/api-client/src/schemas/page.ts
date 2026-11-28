import { z } from 'zod';
import { AccountSchema } from './account.ts';

// A list envelope with cursor pagination. `nextCursor` is null on the last page: the one nullable field.

export function pageOf<T extends z.ZodType>(item: T) {
  return z.strictObject({
    items: z.array(item),
    page: z.strictObject({
      limit: z.int().positive(),
      total: z.int().nonnegative(),
      nextCursor: z.string().min(1).nullable(),
    }),
  });
}

export const AccountPageSchema = pageOf(AccountSchema);
export type AccountPage = z.output<typeof AccountPageSchema>;
