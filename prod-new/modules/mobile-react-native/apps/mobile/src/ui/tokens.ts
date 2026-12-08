import raw from '@ds-scope/tokens/json';
import type { TextStyle } from 'react-native';

/**
 * THE TOKEN MODULE: the only file of the app that turns a design-system value into a number or a colour. Every style in the app reads from
 * `Theme`; a raw colour or number anywhere else is refused by the guard test and by the module check. The values are the design system's own
 * (`@ds-scope/tokens/json`, generated from the same DTCG sources as the CSS the web apps load), converted for React Native: a `rem` length is a
 * number of density-independent points at the CSS root size, a colour is a hex string, a weight a numeric string.
 */
export type Scheme = 'light' | 'dark';
export interface TokenSource {
  readonly shared: Readonly<Record<string, string>>;
  readonly themes: Readonly<Record<Scheme, Readonly<Record<string, string>>>>;
}

/** The CSS root font size every `rem` token is relative to. */
const REM = 16;
const WEIGHTS = ['100', '200', '300', '400', '500', '600', '700', '800', '900'] as const;

function get(table: Readonly<Record<string, string>>, path: string): string {
  const v = table[path];
  if (v === undefined) throw new Error(`design token missing: ${path}`);
  return v;
}

/** `1rem` and `16px` are 16; anything else is an error (a token that is not a length must not reach a length style). */
export function toLength(value: string): number {
  const m = /^(-?\d+(?:\.\d+)?)(rem|px)$/.exec(value);
  if (m === null) throw new Error(`design token is not a length: ${value}`);
  return Number(m[1]) * (m[2] === 'rem' ? REM : 1);
}

export function toNumber(value: string): number {
  const n = Number(value);
  if (value.trim() === '' || !Number.isFinite(n)) throw new Error(`design token is not a number: ${value}`);
  return n;
}

export function toColor(value: string): string {
  if (!/^#(?:[0-9a-f]{6}|[0-9a-f]{8})$/i.test(value)) throw new Error(`design token is not a hex colour: ${value}`);
  return value;
}

function toWeight(value: string): NonNullable<TextStyle['fontWeight']> {
  const w = WEIGHTS.find((x) => x === value);
  if (w === undefined) throw new Error(`design token is not a font weight: ${value}`);
  return w;
}

export interface ActionColors {
  readonly default: string;
  readonly hover: string;
  readonly pressed: string;
  readonly disabled: string;
}

export interface Theme {
  readonly scheme: Scheme;
  readonly color: {
    readonly text: { readonly primary: string; readonly muted: string; readonly disabled: string; readonly onAction: string; readonly negative: string };
    readonly surface: { readonly page: string; readonly disabled: string };
    readonly border: { readonly default: string; readonly focus: string; readonly disabled: string };
    readonly action: { readonly primary: ActionColors; readonly secondary: ActionColors; readonly destructive: ActionColors };
  };
  readonly space: {
    readonly inset: { readonly xs: number; readonly sm: number; readonly md: number; readonly lg: number };
    readonly stack: { readonly xs: number; readonly sm: number; readonly md: number };
    readonly inline: { readonly sm: number; readonly md: number; readonly lg: number };
  };
  readonly radius: { readonly md: number };
  readonly borderWidth: { readonly thin: number; readonly medium: number };
  readonly controlHeight: { readonly sm: number; readonly md: number; readonly lg: number; readonly xl: number };
  readonly fontSize: { readonly sm: number; readonly md: number; readonly lg: number; readonly xl: number; readonly xxl: number };
  readonly fontWeight: { readonly regular: NonNullable<TextStyle['fontWeight']>; readonly medium: NonNullable<TextStyle['fontWeight']>; readonly bold: NonNullable<TextStyle['fontWeight']> };
  readonly lineHeight: { readonly tight: number; readonly normal: number };
}

/** The theme for one scheme, built from a token source (the real one by default; a test passes a broken one). A missing or malformed token throws, at start-up, never at paint time. */
export function buildTheme(scheme: Scheme, source: TokenSource = raw): Theme {
  const sh = source.shared;
  const th = source.themes[scheme];
  const c = (path: string): string => toColor(get(th, `color.${path}`));
  const len = (path: string): number => toLength(get(sh, path));
  const action = (name: 'primary' | 'secondary' | 'destructive'): ActionColors => ({
    default: c(`action.${name}.default`),
    hover: c(`action.${name}.hover`),
    pressed: c(`action.${name}.pressed`),
    disabled: c(`action.${name}.disabled`),
  });
  return {
    scheme,
    color: {
      text: { primary: c('text.primary'), muted: c('text.muted'), disabled: c('text.disabled'), onAction: c('text.onAction'), negative: c('text.negative') },
      surface: { page: c('surface.page'), disabled: c('surface.disabled') },
      border: { default: c('border.default'), focus: c('border.focus'), disabled: c('border.disabled') },
      action: { primary: action('primary'), secondary: action('secondary'), destructive: action('destructive') },
    },
    space: {
      inset: { xs: len('space.inset.xs'), sm: len('space.inset.sm'), md: len('space.inset.md'), lg: len('space.inset.lg') },
      stack: { xs: len('space.stack.xs'), sm: len('space.stack.sm'), md: len('space.stack.md') },
      inline: { sm: len('space.inline.sm'), md: len('space.inline.md'), lg: len('space.inline.lg') },
    },
    radius: { md: len('radius.md') },
    borderWidth: { thin: len('borderWidth.thin'), medium: len('borderWidth.medium') },
    controlHeight: { sm: len('controlHeight.sm'), md: len('controlHeight.md'), lg: len('controlHeight.lg'), xl: len('controlHeight.xl') },
    fontSize: { sm: len('fontSize.sm'), md: len('fontSize.md'), lg: len('fontSize.lg'), xl: len('fontSize.xl'), xxl: len('fontSize.2xl') },
    fontWeight: { regular: toWeight(get(sh, 'font.weight.regular')), medium: toWeight(get(sh, 'font.weight.medium')), bold: toWeight(get(sh, 'font.weight.bold')) },
    lineHeight: { tight: toNumber(get(sh, 'lineHeight.tight')), normal: toNumber(get(sh, 'lineHeight.normal')) },
  };
}

export const THEMES: Readonly<Record<Scheme, Theme>> = { light: buildTheme('light'), dark: buildTheme('dark') };

/** Extra hit area (points) around a control shorter than the large control height, split over top and bottom: every size is at least as easy to press as the large one. */
export function touchSlop(theme: Theme, size: keyof Theme['controlHeight']): { readonly top: number; readonly bottom: number } {
  const gap = Math.max(0, theme.controlHeight.lg - theme.controlHeight[size]) / 2;
  return { top: gap, bottom: gap };
}
