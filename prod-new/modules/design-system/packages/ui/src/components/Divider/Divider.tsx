import { useCallback } from 'react';
import type { ComponentPropsWithRef, Ref } from 'react';
import { cx } from '../../internal/cx.ts';
import { useReportOnce } from '../../internal/devReport.ts';
import './Divider.css';

export const DIVIDER_ORIENTATIONS = ['horizontal', 'vertical'] as const;
export type DividerOrientation = (typeof DIVIDER_ORIENTATIONS)[number];
export const DIVIDER_SPACINGS = ['none', 'sm', 'md', 'lg'] as const;
export type DividerSpacing = (typeof DIVIDER_SPACINGS)[number];

/** A divider is static: only these caller attributes reach the DOM (plus lower-case `data-*`). No role, no aria-*, no tabIndex, no event handler, no children, no markup injection. */
const ALLOWED = ['id', 'title', 'lang', 'dir'] as const;

export type DividerProps = Pick<ComponentPropsWithRef<'hr'>, (typeof ALLOWED)[number] | 'className'> & {
  /** The element: an `hr`, or a `div` when vertical or decorative. */
  ref?: Ref<HTMLElement>;
  /** Default `horizontal`. A vertical divider is a `div` with the separator role and `aria-orientation="vertical"`. */
  orientation?: DividerOrientation;
  /** A purely visual rule inside a group: no separator semantics (the none role, on a `div`). */
  decorative?: boolean;
  /** The margin across the rule, from the stack (horizontal) or inline (vertical) spacing tokens. Default `none`. */
  spacing?: DividerSpacing;
};

const DATA_ATTRIBUTE = /^data-[a-z0-9_.:-]+$/;

/** A decorative rule is presentation only: a title on it would make the none role an unknown in real browsers. */
function withoutTitle(kept: Record<string, unknown>): Record<string, unknown> {
  const { title: _title, ...rest } = kept;
  return rest;
}

/** The DOM props from an allowlist, whatever the types said; the second value names what was dropped. */
function domProps(props: Record<string, unknown>): { kept: Record<string, unknown>; dropped: string[] } {
  const kept: Record<string, unknown> = {};
  const dropped: string[] = [];
  for (const [key, value] of Object.entries(props)) {
    if (value === undefined) continue;
    if (key === 'orientation' || key === 'spacing' || key === 'decorative' || key === 'className' || key === 'ref') continue;
    if (ALLOWED.some((a) => a === key) || DATA_ATTRIBUTE.test(key)) kept[key] = value;
    else dropped.push(key);
  }
  return { kept, dropped };
}

/** The semantics each shape carries. Spread, not written as JSX attributes: a separator is static and has no accessible name to assert. */
const DECORATIVE = { role: 'none' } as const;
const VERTICAL = { role: 'separator', 'aria-orientation': 'vertical' } as const;

function isOneOf<T extends string>(allowed: readonly T[], value: unknown): value is T {
  return allowed.some((a) => a === value);
}

function pick<T extends string>(value: unknown, allowed: readonly T[], fallback: T): { value: T; bad: boolean } {
  return isOneOf(allowed, value) ? { value, bad: false } : { value: fallback, bad: value !== undefined };
}

/**
 * A static separator (WAI-ARIA `separator`, not focusable): an `<hr>` by default, which carries the implicit separator role.
 * Vertical renders a `div` with the separator role and `aria-orientation` vertical; horizontal omits `aria-orientation`, it being the default.
 * `decorative` renders a `div` with the none role, no separator semantics. The colour is the subtle border token and stays visible in forced-colors mode.
 * It never throws. An invalid `orientation` or `spacing` at run time falls back to the default and reports ONCE in development (`useReportOnce`).
 */
export function Divider(props: DividerProps) {
  const { orientation: o, spacing: s, decorative = false, className, ref } = props;
  const { kept, dropped } = domProps({ ...props });
  const setRef = useCallback(
    (node: HTMLElement | null) => {
      if (typeof ref === 'function') ref(node);
      else if (ref) ref.current = node;
    },
    [ref],
  );
  const orientation = pick(o, DIVIDER_ORIENTATIONS, 'horizontal');
  const spacing = pick(s, DIVIDER_SPACINGS, 'none');
  const problems = [orientation.bad ? `invalid orientation "${String(o)}"` : '', spacing.bad ? `invalid spacing "${String(s)}"` : '', dropped.length > 0 ? `unsupported props dropped (${dropped.join(', ')})` : ''].filter(Boolean);
  const fallbacks = [orientation.bad ? 'orientation horizontal' : '', spacing.bad ? 'spacing none' : ''].filter(Boolean);
  useReportOnce(problems.length === 0 ? undefined : `Divider: ${problems.join('; ')}${fallbacks.length > 0 ? `; falls back to ${fallbacks.join(' and ')}` : ''}`);
  const classes = cx('ds-divider', `ds-divider--${orientation.value}`, `ds-divider--spacing-${spacing.value}`, className);
  if (decorative) return <div {...withoutTitle(kept)} {...DECORATIVE} ref={setRef} className={classes} />;
  if (orientation.value === 'vertical') return <div {...kept} ref={setRef} {...VERTICAL} className={classes} />;
  return <hr {...kept} ref={setRef} className={classes} />;
}
