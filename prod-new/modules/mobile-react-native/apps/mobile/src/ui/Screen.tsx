import type { ReactNode } from 'react';
import { ScrollView } from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';
import { useTheme } from './useTheme.ts';

/**
 * THE ROOT OF EVERY TOP-LEVEL SCREEN (guard rule `screen-root`): a safe-area view (status bar, notch, home indicator) that paints the page background
 * from the theme, so the screen does not depend on the native root background (which on Android follows the scheme only with `expo-system-ui`, installed; README,
 * "Check on a device"), around a scroll view (large Dynamic Type or font scale can make the content taller than the screen; a clipped screen is a broken one).
 */
export function Screen({ children, testID = 'screen' }: { readonly children?: ReactNode; readonly testID?: string }) {
  const theme = useTheme();
  return (
    <SafeAreaView testID={testID} style={{ flex: 1, backgroundColor: theme.color.surface.page }}>
      <ScrollView testID={`${testID}-scroll`} contentContainerStyle={{ flexGrow: 1, padding: theme.space.inset.lg, gap: theme.space.stack.md }} keyboardShouldPersistTaps="handled">
        {children}
      </ScrollView>
    </SafeAreaView>
  );
}
