import { useColorScheme } from 'react-native';
import { THEMES } from './tokens.ts';
import type { Theme } from './tokens.ts';

/** The theme for the system appearance (`app.json` sets `userInterfaceStyle: automatic`). An unknown value reads as light. */
export function useTheme(): Theme {
  return useColorScheme() === 'dark' ? THEMES.dark : THEMES.light;
}
