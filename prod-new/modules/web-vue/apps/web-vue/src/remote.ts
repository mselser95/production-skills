import type { ApiError, ParseResult } from '@ds-scope/api-client';

/** One request: it gets the signal to pass on to the client and returns the client's typed result. */
export type Fetcher<T> = (signal: AbortSignal) => Promise<ParseResult<T>>;

/** The answer a `Remote` holds. Only `DataView` reads it (through `openRemote`); a screen never sees this type's fields. */
export type RemoteState<T> =
  | { readonly status: 'loading' }
  | { readonly status: 'ready'; readonly value: T }
  | { readonly status: 'error'; readonly error: ApiError };

/** The key under which a `Remote` keeps its state. A screen that does not import it cannot name it, and only `useRemote.ts` may import a VALUE from this file. */
export const SLOT: unique symbol = Symbol('remote-state');

/**
 * What a screen holds: an opaque handle. PUBLIC, and nothing else: `isLoading` (to disable a button while a request is in
 * flight) and `reload` (to ask again). The value and the error are inside, reachable only through `openRemote` (`src/openRemote.ts`), which
 * only `DataView.tsx` may import (guard rule `remote-open`). `remote.value` does not compile.
 */
export interface Remote<T> {
  readonly isLoading: boolean;
  readonly reload: () => void;
  readonly [SLOT]: RemoteState<T>;
}

/** Wrap a state: the one constructor, used by `useRemote` (and by tests). */
export function makeRemote<T>(state: RemoteState<T>, reload: () => void): Remote<T> {
  return { isLoading: state.status === 'loading', reload, [SLOT]: state };
}
