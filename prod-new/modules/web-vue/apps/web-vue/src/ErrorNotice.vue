<script setup lang="ts">
import type { ErrorView } from '@ds-scope/api-client';
import Button from './ui/Button.vue';

interface Wording {
  readonly title: string;
  readonly detail: string;
}

/**
 * User-facing text per error view, one entry for each (the Record type makes a missing one a compile error). The wording
 * separates the three families a person acts on differently: could not reach the server (network), the server said no (http),
 * and the answer was not understood (schema, body). Nothing here is read from the response: not a body, not a message.
 */
const WORDING: Record<ErrorView['view'], Wording> = {
  offline: { title: 'Cannot reach the server', detail: 'Check your connection and try again.' },
  timeout: { title: 'The server took too long to answer', detail: 'Try again in a moment.' },
  cancelled: { title: 'The request was cancelled', detail: 'Nothing was loaded.' },
  'server-unavailable': { title: 'The service is not available right now', detail: 'This is on our side. Try again in a moment.' },
  'not-found': { title: 'Account not found', detail: 'There is no account with that number.' },
  'sign-in': { title: 'Sign in to continue', detail: 'Your session is missing or has ended.' },
  forbidden: { title: 'No access', detail: 'You are not allowed to see this account.' },
  rejected: { title: 'The request was rejected', detail: 'The service refused it. Trying again will not help.' },
  'unexpected-data': { title: 'The response was not understood', detail: 'The service answered with data this app cannot read, so nothing is shown. Trying again will not help.' },
  bug: { title: 'Something went wrong in the app', detail: 'This is a defect, not a network problem.' },
};

// The `error` slot of DataView hands `view` and `retry`; the retry button exists when `retry` does.
const props = defineProps<{ view: ErrorView['view']; retry: (() => void) | undefined }>();
</script>

<template>
  <div role="alert" class="web-error">
    <p class="web-error__title">{{ WORDING[props.view].title }}</p>
    <p>{{ WORDING[props.view].detail }}</p>
    <Button v-if="props.retry !== undefined" variant="secondary" @click="props.retry">Try again</Button>
  </div>
</template>
