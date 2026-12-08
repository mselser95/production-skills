import { View } from 'react-native';
import { SafeAreaProvider, SafeAreaView } from 'react-native-safe-area-context';
import { AppBoundary } from './AppBoundary.tsx';
import { AccountSummary } from './features/account/AccountSummary.tsx';
import type { Source } from './shared/source.ts';
import { StartupError } from './StartupError.tsx';
import type { ConfigResult } from './shared/config.ts';
import { AppText, useTheme } from './ui/index.ts';

export interface AppProps {
  readonly source: Source;
  readonly accountId: number;
}

/** The frame: the one title of the screen and the account summary, inside the safe area (status bar, notch, home indicator). */
export function App({ source, accountId }: AppProps) {
  const theme = useTheme();
  return (
    <SafeAreaView style={{ flex: 1, backgroundColor: theme.color.surface.page }}>
      <View testID="app-frame" style={{ flex: 1, padding: theme.space.inset.lg, gap: theme.space.stack.md }}>
        <AppText variant="title">Account summary</AppText>
        <AccountSummary source={source} accountId={accountId} />
      </View>
    </SafeAreaView>
  );
}

export interface RootProps {
  readonly config: ConfigResult;
  /** Builds the real source from a validated configuration; tests pass a fake. */
  readonly createSource: (config: Extract<ConfigResult, { ok: true }>['value']) => Source;
  readonly accountId: number;
}

/** What `registerRootComponent` mounts: the error boundary around either the app (valid configuration) or the start-up error (not). */
export function Root({ config, createSource, accountId }: RootProps) {
  return (
    <SafeAreaProvider>
      <AppBoundary>{config.ok ? <App source={createSource(config.value)} accountId={accountId} /> : <StartupError problem={config.problem} />}</AppBoundary>
    </SafeAreaProvider>
  );
}
