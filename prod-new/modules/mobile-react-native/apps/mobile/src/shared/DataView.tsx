import { useEffect, useRef } from 'react';
import type { ReactNode } from 'react';
import { AccessibilityInfo, View } from 'react-native';
import { describeError } from '@ds-scope/api-client';
import type { ErrorView } from '@ds-scope/api-client';
import { openRemote } from './openRemote.ts';
import type { Remote } from './remote.ts';

/** What the `error` render prop receives: the view name and a retry, and NOT the error object (a screen may not touch it; `ErrorNotice` writes text per view). `retry` exists ONLY when trying the same call again can help (network, timeout, 408, 429, 5xx). */
export interface ErrorInfo {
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

/** What the screen reader is told when the state changes: fixed text, never read from a response. */
export const ANNOUNCEMENT = { loading: 'Loading', ready: 'Loaded', error: 'Could not load' } as const;

/**
 * The ONLY way the app renders a remote result: the value sits inside the opaque `Remote` handle and this is the one file that opens it
 * (`openRemote`). It owns the live region (`accessibilityLiveRegion` on Android, an explicit announcement on iOS, which has no live regions)
 * that tells a screen-reader user loading to ready or error, and `busy` while loading.
 */
export function DataView<T>({ remote, isEmpty, loading, empty, error, ready }: DataViewProps<T>) {
  const state = openRemote(remote);
  const previous = useRef<string | null>(null);
  useEffect(() => {
    // The first render is not an announcement: only a CHANGE of state is (a screen reader reads the screen itself on arrival).
    if (previous.current !== null && previous.current !== state.status) AccessibilityInfo.announceForAccessibility(ANNOUNCEMENT[state.status]);
    previous.current = state.status;
  }, [state.status]);
  let content: ReactNode;
  if (state.status === 'loading') {
    content = loading();
  } else if (state.status === 'error') {
    const view = describeError(state.error);
    content = error({ view: view.view, retry: view.retryable ? remote.reload : undefined });
  } else {
    content = isEmpty(state.value) ? empty() : ready(state.value);
  }
  return (
    <View testID="data-region" accessibilityLiveRegion="polite" accessibilityState={{ busy: state.status === 'loading' }}>
      {content}
    </View>
  );
}
