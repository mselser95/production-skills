import { z } from 'zod';

// A statement: the shipped example of a NULLABLE NESTED OBJECT (`billing`: an object the API sends as null when nobody is billed)
// and an ARRAY OF OBJECTS (`lines`: empty on a statement with nothing on it). It has no endpoint in this package: it is a target
// of the replay and the schema walk, so that both capabilities are exercised, and the model for a resource that needs them.
// Its two fixtures show it together: one with a billing party and lines, one with billing null and no lines.
export const StatementSchema = z.strictObject({
  id: z.int().positive(),
  billing: z.strictObject({ name: z.string().min(1).max(200) }).nullable(),
  lines: z.array(z.strictObject({ sku: z.string().min(1).max(64), qty: z.int().positive() })),
});
export type Statement = z.output<typeof StatementSchema>;
