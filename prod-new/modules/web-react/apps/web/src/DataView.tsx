import { useRef } from 'react';
import type { ReactNode } from 'react';
import { describeError } from '@ds-scope/api-client';
import type { ApiError, ErrorView } from '@ds-scope/api-client';
import type { Remote } from './useRemote.ts';

/** What the `error` render prop receives. `retry` exists ONLY when trying the same call again can help (network, timeout, 408, 429, 5xx). */
export interface ErrorInfo {
  readonly error: ApiError;
  readonly view: ErrorView['view'];
  readonly retry: (() => void) | undefined;
}

/** All five props are required: leaving one out does not compile, so a screen cannot forget a state. */
export interface DataViewProps<T> {
  readonly remote: Remote<T>;
  /** A ready value that has nothing to show. Say it explicitly, even for a value that is never empty: `() => false`. */
  readonly isEmpty: (value: T) => boolean;
  readonly loading: () => ReactNode;
  readonly empty: () => ReactNode;
  readonly error: (info: ErrorInfo) => ReactNode;
  readonly ready: (value: T) => ReactNode;
}

/**
 * The ONLY way the app renders a remote result. It owns the live region that announces loading to ready or error
 * (`aria-live="polite"`, `aria-busy` while loading) and the focus: a retry moves focus to the region first, because the
 * button that was clicked is about to leave the page.
 */
export function DataView<T>({ remote, isEmpty, loading, empty, error, ready }: DataViewProps<T>) {
  const region = useRef<HTMLDivElement>(null);
  let content: ReactNode;
  if (remote.status === 'loading') {
    content = loading();
  } else if (remote.status === 'error') {
    const view = describeError(remote.error);
    const reload = remote.reload;
    const retry = view.retryable
      ? () => {
          region.current?.focus();
          reload();
        }
      : undefined;
    content = error({ error: remote.error, view: view.view, retry });
  } else {
    content = isEmpty(remote.value) ? empty() : ready(remote.value);
  }
  return (
    <div ref={region} tabIndex={-1} aria-live="polite" aria-busy={remote.status === 'loading'} className="web-region">
      {content}
    </div>
  );
}
