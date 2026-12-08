import { Component } from 'react';
import type { ReactNode } from 'react';
import { View } from 'react-native';
import { AppText, useTheme } from './ui/index.ts';

/** The one fixed message of a crash: nothing of the error is shown or logged, because it can hold anything (a URL, a body, a name). */
export const CRASH_MESSAGE = 'Something went wrong. Close the app and open it again.';

function Crashed() {
  const theme = useTheme();
  return (
    <View testID="crash" accessible accessibilityRole="alert" style={{ padding: theme.space.inset.lg }}>
      <AppText>{CRASH_MESSAGE}</AppText>
    </View>
  );
}

/** Catches an error thrown while rendering below it and shows `CRASH_MESSAGE`. Price: no error reporting at all (the web apps have none either). */
export class AppBoundary extends Component<{ readonly children: ReactNode }, { readonly crashed: boolean }> {
  override state = { crashed: false };

  static getDerivedStateFromError(): { crashed: boolean } {
    return { crashed: true };
  }

  override render(): ReactNode {
    return this.state.crashed ? <Crashed /> : this.props.children;
  }
}
