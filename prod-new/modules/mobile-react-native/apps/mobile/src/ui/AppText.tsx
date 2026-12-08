import type { ReactNode } from 'react';
import { Text } from 'react-native';
import type { TextProps } from 'react-native';
import type { Theme } from './tokens.ts';
import { useTheme } from './useTheme.ts';

export type TextVariant = 'body' | 'title' | 'label';
export type TextSize = 'sm' | 'md' | 'lg' | 'xl';

export interface AppTextProps extends Omit<TextProps, 'style' | 'accessibilityRole' | 'role'> {
  variant?: TextVariant;
  /** A colour from the theme (the caller reads it from `useTheme()`); the default is the primary text colour. */
  color?: string;
  /** Only for `label`: the size of the control the label sits in. */
  size?: TextSize;
  children?: ReactNode;
}

/** The type of one variant, from the theme only. Pure. */
export function textStyle(theme: Theme, variant: TextVariant, size: TextSize, color: string | undefined) {
  const fontSize = variant === 'title' ? theme.fontSize.xxl : variant === 'label' ? theme.fontSize[size] : theme.fontSize.md;
  return {
    color: color ?? theme.color.text.primary,
    fontSize,
    fontWeight: variant === 'title' ? theme.fontWeight.bold : variant === 'label' ? theme.fontWeight.medium : theme.fontWeight.regular,
    lineHeight: fontSize * (variant === 'body' ? theme.lineHeight.normal : theme.lineHeight.tight),
  } as const;
}

/** Text in the design system's type scale. `title` is announced as a heading. The system font is used (a CSS font stack is not a React Native font name). */
export function AppText({ variant = 'body', color, size = 'md', children, ...rest }: AppTextProps) {
  const theme = useTheme();
  return (
    <Text {...rest} accessibilityRole={variant === 'title' ? 'header' : undefined} style={textStyle(theme, variant, size, color)}>
      {children}
    </Text>
  );
}
