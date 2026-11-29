import type { Account, ParseResult } from '@ds-scope/api-client';

/**
 * THE SEAM. Everything a screen knows about the backend is this interface: screens take a `Source` as a prop, tests pass a
 * fake, `src/wiring.ts` builds the real one over `@ds-scope/api-client`. A screen never imports an endpoint function.
 * Each method takes the abort signal and returns the client's typed result; none of them rejects.
 */
export interface Source {
  readonly getAccount: (id: number, signal: AbortSignal) => Promise<ParseResult<Account>>;
}
