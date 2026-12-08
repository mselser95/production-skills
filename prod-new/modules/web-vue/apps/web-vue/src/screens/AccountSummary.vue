<script setup lang="ts">
import { formatMoney, orPlaceholder } from '@ds-scope/format';
import DataView from '../DataView.vue';
import ErrorNotice from '../ErrorNotice.vue';
import { LOCALE } from '../locale.ts';
import type { Source } from '../source.ts';
import Button from '../ui/Button.vue';
import { useRemote } from '../useRemote.ts';

// One account: its display name and its balance. The balance arrives as a decimal STRING and a currency code and is shown
// exactly as `formatMoney` returns it (a failed format shows the placeholder). EMPTY: one account is either there or it is
// an error, so this screen has no empty state; `isEmpty` says so and the `empty` slot is still written out.
const props = defineProps<{ source: Source; accountId: number }>();
const remote = useRemote(
  () => ['account', props.accountId],
  (signal) => props.source.getAccount(props.accountId, signal),
);
</script>

<template>
  <section aria-labelledby="account-summary-title">
    <h2 id="account-summary-title">Account</h2>
    <Button variant="secondary" :loading="remote.isLoading" @click="remote.reload">Refresh</Button>
    <DataView :remote="remote" :is-empty="() => false">
      <template #loading><p>Loading the account.</p></template>
      <template #empty><p>There is no account to show.</p></template>
      <template #error="info"><ErrorNotice :view="info.view" :retry="info.retry" /></template>
      <template #ready="{ value: account }">
        <dl class="web-summary">
          <dt>Name</dt>
          <dd>{{ account.displayName }}</dd>
          <dt>Balance</dt>
          <dd>{{ orPlaceholder(formatMoney(account.balance.amount, account.balance.currency, { locale: LOCALE })) }}</dd>
        </dl>
      </template>
    </DataView>
  </section>
</template>
