<script setup lang="ts">
import { onErrorCaptured, ref } from 'vue';
import AccountSummary from './screens/AccountSummary.vue';
import type { Source } from './source.ts';

// The page frame: the ONE `<main>` and the ONE `<h1>`. A screen renders a `<section>` with an `<h2>`, never either of these.
defineProps<{ source: Source; accountId: number }>();

// The error-boundary equivalent: an error thrown while a descendant renders or runs a lifecycle hook is swallowed here (`false` stops it
// travelling to the app's global handler) and replaced by one fixed message. Nothing of the error is shown or logged: it can hold anything.
const failed = ref(false);
onErrorCaptured(() => {
  failed.value = true;
  return false;
});
</script>

<template>
  <main class="web-app">
    <h1>Account summary</h1>
    <p v-if="failed" role="alert" class="web-error web-error__title">Something went wrong in the app. Reload the page to try again.</p>
    <AccountSummary v-else :source="source" :account-id="accountId" />
  </main>
</template>
