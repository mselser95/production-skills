import { SLOT } from './remote.ts';
import type { Remote, RemoteState } from './remote.ts';

/** Open a handle: the one reader of the value and the error. Only `DataView.vue` may import this file (guard rule `remote-open`). */
export function openRemote<T>(remote: Remote<T>): RemoteState<T> {
  return remote[SLOT];
}
