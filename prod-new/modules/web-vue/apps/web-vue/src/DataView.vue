<script setup lang="ts" generic="T">
import { computed, ref } from 'vue';
import { describeError } from '@ds-scope/api-client';
import type { ErrorView } from '@ds-scope/api-client';
import { openRemote } from './openRemote.ts';
import type { Remote } from './remote.ts';

/** What the `error` slot receives: the view name and a retry, and NOT the error object (a screen may not touch it; `ErrorNotice` writes text per view). `retry` exists ONLY when trying the same call again can help (network, timeout, 408, 429, 5xx). */
export interface ErrorInfo {
  readonly view: ErrorView['view'];
  readonly retry: (() => void) | undefined;
}

// The ONLY way the app renders a remote result: the value sits inside the opaque `Remote` handle and this is the one file that opens it
// (`openRemote`). It owns the live region that announces loading to ready or error (`aria-live="polite"`, `aria-busy` while loading) and the
// focus: a retry moves focus to the region first, because the button that was clicked is about to leave the page. `isEmpty` is required:
// say explicitly that a ready value has nothing to show, even for a value that is never empty (`() => false`). The four slots (`loading`,
// `empty`, `error`, `ready`) are all required too: the guard test (`dataview-slots`) fails a use of <DataView> that leaves one out.
const props = defineProps<{ remote: Remote<T>; isEmpty: (value: T) => boolean }>();
defineSlots<{
  loading(): unknown;
  empty(): unknown;
  error(info: ErrorInfo): unknown;
  ready(props: { value: T }): unknown;
}>();

const region = ref<HTMLDivElement | null>(null);

type Shown =
  | { readonly kind: 'loading' }
  | { readonly kind: 'empty' }
  | { readonly kind: 'error'; readonly info: ErrorInfo }
  | { readonly kind: 'ready'; readonly value: T };

const shown = computed<Shown>(() => {
  const state = openRemote(props.remote);
  if (state.status === 'loading') return { kind: 'loading' };
  if (state.status === 'error') {
    const view = describeError(state.error);
    const reload = props.remote.reload;
    const retry = view.retryable
      ? () => {
          region.value?.focus();
          reload();
        }
      : undefined;
    return { kind: 'error', info: { view: view.view, retry } };
  }
  return props.isEmpty(state.value) ? { kind: 'empty' } : { kind: 'ready', value: state.value };
});
</script>

<template>
  <div ref="region" tabindex="-1" aria-live="polite" :aria-busy="shown.kind === 'loading'" class="web-region">
    <slot v-if="shown.kind === 'loading'" name="loading" />
    <slot v-else-if="shown.kind === 'error'" name="error" :view="shown.info.view" :retry="shown.info.retry" />
    <slot v-else-if="shown.kind === 'empty'" name="empty" />
    <slot v-else name="ready" :value="shown.value" />
  </div>
</template>
