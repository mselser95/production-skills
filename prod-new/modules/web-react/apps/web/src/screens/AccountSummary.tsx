import { useCallback } from 'react';
import { formatMoney, orPlaceholder } from '@ds-scope/format';
import { Button } from '@ds-scope/ui';
import { DataView } from '../DataView.tsx';
import { ErrorNotice } from '../ErrorNotice.tsx';
import { LOCALE } from '../locale.ts';
import type { Source } from '../source.ts';
import { useRemote } from '../useRemote.ts';

export interface AccountSummaryProps {
  readonly source: Source;
  readonly accountId: number;
}

/**
 * One account: its display name and its balance. The balance arrives as a decimal STRING and a currency code and is shown
 * exactly as `formatMoney` returns it (a failed format shows the placeholder). EMPTY: one account is either there or it is
 * an error, so this screen has no empty state; `isEmpty` says so and `empty` is still written out.
 */
export function AccountSummary({ source, accountId }: AccountSummaryProps) {
  const load = useCallback((signal: AbortSignal) => source.getAccount(accountId, signal), [source, accountId]);
  const remote = useRemote(load);
  return (
    <section aria-labelledby="account-summary-title">
      <h2 id="account-summary-title">Account</h2>
      <Button variant="secondary" loading={remote.status === 'loading'} onClick={remote.reload}>
        Refresh
      </Button>
      <DataView
        remote={remote}
        isEmpty={() => false}
        loading={() => <p>Loading the account.</p>}
        empty={() => <p>There is no account to show.</p>}
        error={(info) => <ErrorNotice info={info} />}
        ready={(account) => (
          <dl className="web-summary">
            <dt>Name</dt>
            <dd>{account.displayName}</dd>
            <dt>Balance</dt>
            <dd>{orPlaceholder(formatMoney(account.balance.amount, account.balance.currency, { locale: LOCALE }))}</dd>
          </dl>
        )}
      />
    </section>
  );
}
