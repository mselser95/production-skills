import type { ReactNode } from 'react';
import { ActivityIndicator, Pressable, StyleSheet, View } from 'react-native';
import type { PressableProps, StyleProp, ViewStyle } from 'react-native';
import { AppText } from './AppText.tsx';
import { touchSlop } from './tokens.ts';
import type { Theme } from './tokens.ts';
import { useTheme } from './useTheme.ts';

/** Variants the theme contract can express: one per `color.action.<name>` group (the same list as the web Button). */
export const BUTTON_VARIANTS = ['primary', 'secondary', 'destructive'] as const;
export type ButtonVariant = (typeof BUTTON_VARIANTS)[number];

/** Sizes the theme contract can express: one per `controlHeight.<name>` (the same list as the web Button). */
export const BUTTON_SIZES = ['sm', 'md', 'lg', 'xl'] as const;
export type ButtonSize = (typeof BUTTON_SIZES)[number];

/** Props the component owns outright: a caller cannot set them, so the loading and disabled state can never be contradicted from outside. */
type Owned = 'accessibilityState' | 'aria-busy' | 'aria-disabled' | 'disabled' | 'onPress' | 'children' | 'style' | 'accessibilityRole' | 'hitSlop';

export interface ButtonProps extends Omit<PressableProps, Owned> {
  variant?: ButtonVariant;
  size?: ButtonSize;
  /**
   * Busy state. The button stays focusable (it is not `disabled` for the system), announces `busy` and `disabled` through `accessibilityState`,
   * and does not call `onPress`. While loading the component's own state wins over whatever the caller passed (`aria-busy`, `aria-disabled`,
   * `accessibilityState`, `disabled`): the same rule the web Buttons follow.
   */
  loading?: boolean;
  /** Not interactive and announced as disabled. */
  disabled?: boolean;
  onPress?: () => void;
  /** Decorative icon before the label. Hidden from assistive technology: the name comes from the label. */
  leadingIcon?: ReactNode;
  /** Decorative icon after the label. Hidden from assistive technology: the name comes from the label. */
  trailingIcon?: ReactNode;
  /** The label. `null`, `undefined`, `false` and the empty string render no label (and no empty gap). */
  children?: ReactNode;
  style?: StyleProp<ViewStyle>;
}

/** Props a caller must not set, removed at RUN time too (the type already omits them, but a spread or a cast gets past a type). */
const OWNED_KEYS = ['accessibilityState', 'aria-busy', 'aria-disabled', 'disabled', 'accessibilityRole', 'hitSlop'] as const;

function withoutOwned<T extends object>(props: T): T {
  const copy = { ...props } as Record<string, unknown>;
  for (const key of OWNED_KEYS) delete copy[key];
  return copy as T;
}

const present = (node: ReactNode): boolean => node !== null && node !== undefined && node !== false && node !== '';

/** The look of one variant and size, from the theme only. Pure, so a test can read the values without rendering. */
export function buttonStyle(theme: Theme, variant: ButtonVariant, size: ButtonSize, state: { readonly pressed: boolean; readonly disabled: boolean }): ViewStyle {
  const action = theme.color.action[variant];
  const base: ViewStyle = {
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'center',
    gap: theme.space.inline.sm,
    minHeight: theme.controlHeight[size],
    paddingVertical: theme.space.inset.xs,
    paddingHorizontal: size === 'sm' ? theme.space.inline.sm : size === 'md' ? theme.space.inline.md : theme.space.inline.lg,
    borderWidth: theme.borderWidth.thin,
    borderRadius: theme.radius.md,
  };
  if (state.disabled) return { ...base, backgroundColor: theme.color.surface.disabled, borderColor: theme.color.border.disabled };
  return {
    ...base,
    backgroundColor: state.pressed ? action.pressed : action.default,
    borderColor: variant === 'secondary' ? theme.color.border.default : action.default,
  };
}

export function buttonTextColor(theme: Theme, variant: ButtonVariant, disabled: boolean): string {
  if (disabled) return theme.color.text.disabled;
  return variant === 'secondary' ? theme.color.text.primary : theme.color.text.onAction;
}

/**
 * A `Pressable` with role `button`. Loading and disabled are separate on purpose, as on the web: LOADING keeps the button focusable and
 * announced (`busy` + `disabled` in `accessibilityState`) and swallows the press; DISABLED is the system's own `disabled`. The spinner takes the
 * place of the leading icon, else of the trailing icon when it is the only content, else it sits beside the label (the web rule, same three cases).
 * Touch target: a control shorter than the large control height gets a hit slop up to it, so the small and medium sizes are still easy to press.
 */
export function Button({ variant = 'primary', size = 'md', loading = false, disabled = false, onPress, leadingIcon, trailingIcon, children, style, ...rest }: ButtonProps) {
  const theme = useTheme();
  const inert = loading || disabled;
  const color = buttonTextColor(theme, variant, disabled);
  const overLeading = loading && present(leadingIcon);
  const overTrailing = loading && !present(children) && !present(leadingIcon) && present(trailingIcon);
  const beside = loading && !overLeading && !overTrailing;
  const spinner = <ActivityIndicator testID="button-spinner" color={color} size="small" accessibilityElementsHidden importantForAccessibility="no-hide-descendants" />;
  const slot = (icon: ReactNode, busy: boolean) => (
    <View accessibilityElementsHidden importantForAccessibility="no-hide-descendants" style={styles.icon}>
      <View style={busy ? styles.hidden : undefined}>{icon}</View>
      {busy ? <View style={styles.over}>{spinner}</View> : null}
    </View>
  );
  return (
    <Pressable
      {...withoutOwned(rest)}
      // The name is the label, never the text of a decorative icon inside it.
      accessibilityLabel={rest.accessibilityLabel ?? (typeof children === 'string' && children !== '' ? children : undefined)}
      accessibilityRole="button"
      // The component's state is bound AFTER the caller's props and replaces them: a loading button never announces itself as idle or enabled.
      accessibilityState={{ busy: loading, disabled: inert }}
      // `disabled={false}` would override the `disabled` of accessibilityState (Pressable merges them), so it is passed only when true.
      disabled={disabled ? true : undefined}
      hitSlop={touchSlop(theme, size)}
      onPress={() => {
        if (!inert) onPress?.();
      }}
      style={({ pressed }) => [buttonStyle(theme, variant, size, { pressed, disabled }), style]}
    >
      {beside ? spinner : null}
      {present(leadingIcon) ? slot(leadingIcon, overLeading) : null}
      {present(children) ? (
        <AppText variant="label" color={color} size={size}>
          {children}
        </AppText>
      ) : null}
      {present(trailingIcon) ? slot(trailingIcon, overTrailing) : null}
    </Pressable>
  );
}

// Layout only: no value here is a design decision. (The guard refuses a number or a colour in a style outside the token module.)
const styles = StyleSheet.create({
  icon: { alignItems: 'center', justifyContent: 'center' },
  hidden: { opacity: 0 },
  over: { position: 'absolute' },
});
