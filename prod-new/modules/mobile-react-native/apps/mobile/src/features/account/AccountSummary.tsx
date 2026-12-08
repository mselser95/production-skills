import { View } from 'react-native';
import { formatMoney, orPlaceholder } from '@ds-scope/format';
import { DataView } from '../../shared/DataView.tsx';
import { LOCALE } from '../../shared/locale.ts';
import type { Source } from '../../shared/source.ts';
import { useRemote } from '../../shared/useRemote.ts';
import { AppText, Button, useTheme } from '../../ui/index.ts';
import { ErrorNotice } from './ErrorNotice.tsx';

export interface AccountSummaryProps {
  readonly source: Source;
  readonly accountId: number;
}

/**
 * One account: its display name and its balance. The balance arrives as a decimal STRING and a currency code and is shown exactly as
 * `formatMoney` returns it (a failed format shows the placeholder). EMPTY: one account is either there or it is an error, so this screen has
 * no empty state; `isEmpty` says so and `empty` is still written out. The same four states, the same texts and the one action (Refresh) as the web apps.
 */
export function AccountSummary({ source, accountId }: AccountSummaryProps) {
  const theme = useTheme();
  const remote = useRemote(['account', accountId], (signal) => source.getAccount(accountId, signal));
  return (
    <View testID="account-summary" style={{ gap: theme.space.stack.sm }}>
      <AppText variant="title">Account</AppText>
      <Button testID="refresh-button" variant="secondary" loading={remote.isLoading} onPress={remote.reload}>
        Refresh
      </Button>
      <DataView
        remote={remote}
        isEmpty={() => false}
        loading={() => <AppText testID="loading-text">Loading the account.</AppText>}
        empty={() => <AppText testID="empty-text">There is no account to show.</AppText>}
        error={(info) => <ErrorNotice info={info} />}
        ready={(account) => (
          <View testID="account-ready" style={{ gap: theme.space.stack.xs }}>
            <AppText variant="label" color={theme.color.text.muted}>
              Name
            </AppText>
            <AppText testID="account-name">{account.displayName}</AppText>
            <AppText variant="label" color={theme.color.text.muted}>
              Balance
            </AppText>
            <AppText testID="account-balance">{orPlaceholder(formatMoney(account.balance.amount, account.balance.currency, { locale: LOCALE }))}</AppText>
          </View>
        )}
      />
    </View>
  );
}
