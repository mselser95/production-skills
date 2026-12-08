import { computed, ref, shallowRef, watch } from 'vue';
import type { ComputedRef } from 'vue';
import type { ApiError } from '@ds-scope/api-client';
import { makeRemote } from './remote.ts';
import type { Fetcher, Remote, RemoteState } from './remote.ts';

export type { Fetcher, Remote, RemoteState } from './remote.ts';

/** What identifies one request: a string, or a tuple of primitives. Two evaluations with the same key are the same request. */
export type RemoteKey = string | readonly (string | number | boolean | null)[];

/** What a fetcher that REJECTS or THROWS becomes. The client never rejects, so this is a programming error, shown as the `bug` view. */
const UNEXPECTED: ApiError = { kind: 'request', endpoint: 'unknown', reason: 'unusable-input' };
const LOADING: RemoteState<never> = { status: 'loading' };

/**
 * Runs `fetcher` when the component's scope starts, whenever the value `key()` returns changes, and when `reload` is called. `key` is a
 * GETTER (Vue tracks what it reads, so a reactive prop used in it is what makes the request run again) and it must name EVERYTHING the
 * request depends on, as primitives: a value the fetcher reads but the key leaves out is a stale answer. The fetcher is read when the
 * request starts, so an inline arrow is the normal way to call it: `useRemote(() => ['account', props.accountId], (signal) =>
 * props.source.getAccount(props.accountId, signal))`.
 *
 * Every request owns an AbortController: stopping the watcher (the component's unmount), a new key and a reload abort it, and a response that still arrives
 * from a request that is no longer current is ignored, whatever order the responses come in. The state is recorded WITH the request it
 * answers; a state recorded for another key or round reads as loading, so the old value is never shown for a new key, not even for one
 * render. A fetcher that rejects or throws becomes the `bug` view. Returns a computed ref of the opaque `Remote`.
 */
export function useRemote<T>(key: () => RemoteKey, fetcher: Fetcher<T>): ComputedRef<Remote<T>> {
  const round = ref(0);
  const stamp = computed(() => `${JSON.stringify(key())}#${round.value}`);
  const recorded = shallowRef<{ readonly stamp: string; readonly state: RemoteState<T> } | null>(null);
  watch(
    stamp,
    (current, _previous, onCleanup) => {
      const controller = new AbortController();
      let live = true;
      onCleanup(() => {
        live = false;
        controller.abort();
      });
      const record = (state: RemoteState<T>): void => {
        if (live) recorded.value = { stamp: current, state };
      };
      try {
        fetcher(controller.signal).then(
          (result) => record(result.ok ? { status: 'ready', value: result.value } : { status: 'error', error: result.error }),
          () => record({ status: 'error', error: UNEXPECTED }),
        );
      } catch {
        record({ status: 'error', error: UNEXPECTED });
      }
    },
    { immediate: true, flush: 'sync' },
  );
  const reload = (): void => {
    round.value += 1;
  };
  return computed(() => makeRemote(recorded.value !== null && recorded.value.stamp === stamp.value ? recorded.value.state : LOADING, reload));
}
