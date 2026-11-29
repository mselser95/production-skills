import { useCallback, useEffect, useState } from 'react';
import type { ApiError, ParseResult } from '@ds-scope/api-client';

/** One request: it gets the signal to pass on to the client and returns the client's typed result. */
export type Fetcher<T> = (signal: AbortSignal) => Promise<ParseResult<T>>;

export type RemoteState<T> =
  | { readonly status: 'loading' }
  | { readonly status: 'ready'; readonly value: T }
  | { readonly status: 'error'; readonly error: ApiError };

export type Remote<T> = RemoteState<T> & { readonly reload: () => void };

/** What a fetcher that REJECTS becomes. The client never rejects, so this is a programming error, shown as the `bug` view. */
const UNEXPECTED: ApiError = { kind: 'request', endpoint: 'unknown', reason: 'unusable-input' };

/**
 * Runs `fetcher` when the component mounts and whenever `fetcher` changes (memoise it with `useCallback`) or `reload` is called.
 * Every request owns an AbortController: unmount and a newer request abort it, and a response that still arrives from a
 * request that is no longer current is ignored, whatever order the responses come in.
 */
export function useRemote<T>(fetcher: Fetcher<T>): Remote<T> {
  const [state, setState] = useState<RemoteState<T>>({ status: 'loading' });
  const [round, setRound] = useState(0);
  useEffect(() => {
    const controller = new AbortController();
    let current = true;
    setState({ status: 'loading' });
    fetcher(controller.signal).then(
      (result) => {
        if (current) setState(result.ok ? { status: 'ready', value: result.value } : { status: 'error', error: result.error });
      },
      () => {
        if (current) setState({ status: 'error', error: UNEXPECTED });
      },
    );
    return () => {
      current = false;
      controller.abort();
    };
  }, [fetcher, round]);
  const reload = useCallback(() => setRound((r) => r + 1), []);
  return { ...state, reload };
}
