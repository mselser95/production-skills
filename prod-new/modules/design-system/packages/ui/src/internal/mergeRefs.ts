import { useCallback } from 'react';
import type { Ref, RefCallback } from 'react';

/** Hands `node` to one ref (object or callback) and returns how to let go of it again (a React 19 callback may return its own cleanup). */
function assign<T>(ref: Ref<T> | undefined, node: T): () => void {
  if (typeof ref === 'function') {
    const cleanup = ref(node);
    return typeof cleanup === 'function' ? cleanup : () => ref(null);
  }
  if (ref !== null && ref !== undefined) {
    ref.current = node;
    return () => {
      ref.current = null;
    };
  }
  return () => undefined;
}

/** One callback ref that fills two: the component's own and the caller's forwarded `ref` (React 19: `ref` is an ordinary prop). */
export function useMergedRef<T>(own: Ref<T> | undefined, forwarded: Ref<T> | undefined): RefCallback<T> {
  return useCallback(
    (node: T) => {
      const releaseOwn = assign(own, node);
      const releaseForwarded = assign(forwarded, node);
      return () => {
        releaseOwn();
        releaseForwarded();
      };
    },
    [own, forwarded],
  );
}
