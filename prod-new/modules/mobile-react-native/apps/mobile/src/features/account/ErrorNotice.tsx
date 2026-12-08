import { View } from 'react-native';
import type { ErrorView } from '@ds-scope/api-client';
import type { ErrorInfo } from '../../shared/DataView.tsx';
import { AppText, Button, useTheme } from '../../ui/index.ts';

interface Wording {
  readonly title: string;
  readonly detail: string;
}

/**
 * User-facing text per error view, one entry for each (the Record type makes a missing one a compile error). The wording is the web app's, word
 * for word: the three clients answer the same failure with the same sentence. Nothing here is read from the response: not a body, not a message.
 */
export const WORDING: Record<ErrorView['view'], Wording> = {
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

/** The `error` render prop of a screen: `error={(info) => <ErrorNotice info={info} />}`. The retry button exists when `info.retry` does. */
export function ErrorNotice({ info }: { readonly info: ErrorInfo }) {
  const theme = useTheme();
  const wording = WORDING[info.view];
  return (
    <View
      testID="error-notice"
      style={{
        padding: theme.space.inset.md,
        gap: theme.space.stack.xs,
        borderWidth: theme.borderWidth.thin,
        borderColor: theme.color.border.default,
        borderRadius: theme.radius.md,
      }}
    >
      {/* One accessible element for the two sentences (a screen reader reads them together, as an alert); the retry button stays its own element beside it. */}
      <View accessible accessibilityRole="alert" accessibilityLiveRegion="assertive" style={{ gap: theme.space.stack.xs }}>
        <AppText color={theme.color.text.negative} variant="label">
          {wording.title}
        </AppText>
        <AppText>{wording.detail}</AppText>
      </View>
      {info.retry === undefined ? null : (
        <Button testID="retry-button" variant="secondary" onPress={info.retry}>
          Try again
        </Button>
      )}
    </View>
  );
}
