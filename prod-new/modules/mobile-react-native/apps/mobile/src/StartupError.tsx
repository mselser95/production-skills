import { View } from 'react-native';
import type { ConfigProblem } from './shared/config.ts';
import { AppText, useTheme } from './ui/index.ts';

const TEXT: Record<ConfigProblem, string> = {
  'api-base-url-missing': 'The build has no API address. Set EXPO_PUBLIC_API_BASE_URL and build again.',
  'api-base-url-invalid': 'The API address in this build is not a usable URL.',
  'api-base-url-insecure': 'The API address in this build is not https.',
};

/** Shown instead of the app when the configuration does not validate: visible, and it never echoes the configured value. */
export function StartupError({ problem }: { readonly problem: ConfigProblem }) {
  const theme = useTheme();
  return (
    <View testID="startup-error" style={{ padding: theme.space.inset.lg, gap: theme.space.stack.sm }}>
      <AppText variant="title">The app cannot start</AppText>
      <View accessible accessibilityRole="alert" accessibilityLiveRegion="assertive">
        <AppText>{TEXT[problem]}</AppText>
      </View>
    </View>
  );
}
