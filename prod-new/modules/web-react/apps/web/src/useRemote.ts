import { useCallback, useEffect, useRef, useState } from 'react';
import type { ApiError } from '@ds-scope/api-client';
import { makeRemote } from './remote.ts';
import type { Fetcher, Remote, RemoteState } from './remote.ts';

export type { Fetcher, Remote, RemoteState } from './remote.ts';

/** What identifies one request: a string, or a tuple of primitives. Two renders with the same key are the same request. */
export type RemoteKey = string | readonly (string | number | boolean | null)[];

/** What a fetcher that REJECTS or THROWS becomes. The client never rejects, so this is a programming error, shown as the `bug` view. */
const UNEXPECTED: ApiError = { kind: 'request', endpoint: 'unknown', reason: 'unusable-input' };
const LOADING: RemoteState<never> = { status: 'loading' };

/**
 * Runs `fetcher` when the component mounts, whenever `key` changes, and when `reload` is called. It does NOT re-run because
 * `fetcher` is a new function on every render: the latest `fetcher` is kept in a ref and only the KEY decides, so an inline
 * arrow is the normal way to call it: `useRemote(['account', id], (signal) => source.getAccount(id, signal))`. The key must
 * name EVERYTHING the request depends on (every argument the fetcher reads), as primitives: a value the fetcher reads but the
 * key leaves out is a stale answer.
 *
 * Every request owns an AbortController: unmount, a new key and a reload abort it, and a response that still arrives from a
 * request that is no longer current is ignored, whatever order the responses come in. The state is recorded WITH the request
 * it answers; a state recorded for another key or round reads as loading, so the old value is never shown for a new key, not
 * even for one render. A fetcher that rejects or throws becomes the `bug` view.
 */
export function useRemote<T>(key: RemoteKey, fetcher: Fetcher<T>): Remote<T> {
  const [round, setRound] = useState(0);
  const stamp = `${JSON.stringify(key)}#${round}`;
  const [recorded, setRecorded] = useState<{ readonly stamp: string; readonly state: RemoteState<T> } | null>(null);
  const latest = useRef(fetcher);
  useEffect(() => {
    latest.current = fetcher;
  });
  useEffect(() => {
    const controller = new AbortController();
    let current = true;
    const record = (state: RemoteState<T>): void => {
      if (current) setRecorded({ stamp, state });
    };
    try {
      latest.current(controller.signal).then(
        (result) => record(result.ok ? { status: 'ready', value: result.value } : { status: 'error', error: result.error }),
        () => record({ status: 'error', error: UNEXPECTED }),
      );
    } catch {
      record({ status: 'error', error: UNEXPECTED });
    }
    return () => {
      current = false;
      controller.abort();
    };
  }, [stamp]);
  const reload = useCallback(() => setRound((r) => r + 1), []);
  return makeRemote(recorded !== null && recorded.stamp === stamp ? recorded.state : LOADING, reload);
}
