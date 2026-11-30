import { useEffect, useRef } from 'react';
import type { ReactNode } from 'react';
import { isPresent } from './present.ts';

/**
 * `Omit` on a union keeps only the keys every member shares, which drops the name requirement: a wrapper typed
 * `Omit<CheckboxProps, 'className'>` then fits no member when it spreads its props back. `DistributiveOmit` omits from each member.
 */
export type DistributiveOmit<T, K extends PropertyKey> = T extends unknown ? Omit<T, K> : never;

/**
 * Content a name can come from: whatever React draws, except `null`, `undefined` and booleans (which draw nothing). A caller holding a
 * `string | undefined` must handle the absent case to compile. A `string` is accepted whole: the type cannot tell `''` from a title, so
 * an empty string that arrives at run time is caught by `useUnnamedReport`, not here.
 */
export type NameContent = Exclude<ReactNode, null | undefined | boolean>;

/** `L` unless it is the empty literal: `aria-label=""` and `aria-labelledby=""` do not compile. A `string` that is empty at run time is not visible to the type. */
export type NonEmptyLabel<L extends string> = L extends '' ? never : L;

/**
 * An accessible name the types demand: a control with no visible label must carry `aria-label` or `aria-labelledby`, so the nameless
 * form does not compile. A union, so any of the three is enough (and a caller may give several). `L` is inferred from the label the
 * caller writes, which is how the empty literal is refused; a component that uses `Named` is generic in `L` with a `string` default.
 */
export type Named<L extends string = string> = { children: NameContent } | { 'aria-label': NonEmptyLabel<L> } | { 'aria-labelledby': NonEmptyLabel<L> };

/**
 * The accessible name of a control whose only content is a graphic (an icon button): `aria-label` or `aria-labelledby`, never
 * children, so the nameless form does not compile. A union like `Named`: use `DistributiveOmit`, not `Omit`, in a wrapper.
 */
export type NamedByAttribute<L extends string = string> = { 'aria-label': NonEmptyLabel<L> } | { 'aria-labelledby': NonEmptyLabel<L> };

const usable = (text: unknown): boolean => typeof text === 'string' && text.trim() !== '';

/** Whether a text child, an array of them or a single element gives the control something to be named by (blank strings do not). */
function hasContent(node: ReactNode): boolean {
  if (Array.isArray(node)) return node.some((item: ReactNode) => hasContent(item));
  if (typeof node === 'string') return node.trim() !== '';
  return isPresent(node);
}

function isProduction(): boolean {
  try {
    return process.env.NODE_ENV === 'production';
  } catch {
    // no `process` (a browser build that does not define it): treat as development, where the report is useful
    return false;
  }
}

/**
 * Run time half of the naming rule. The types cannot see a `string` that turns out empty (a title from a content system), so a control
 * left with no content and no non-blank `aria-label` / `aria-labelledby` is reported ONCE per mounted instance (also under StrictMode: a ref keeps the flag across its simulated remount) with `console.error`
 * naming the component, in development only (`process.env.NODE_ENV !== 'production'`, the convention the bundlers rewrite). It never
 * throws and the control renders exactly what it was given: a content glitch must not take the page down. It runs in an effect, so a
 * server render does not report. `byAttributeOnly`: the control's children are a graphic (an icon button), so the message does not offer content as a way to be named.
 */
export function useUnnamedReport(component: string, props: { children?: ReactNode; 'aria-label'?: unknown; 'aria-labelledby'?: unknown }, byAttributeOnly = false): void {
  // a ref, not state: React keeps it across StrictMode's simulated unmount and remount of the effects, so the report stays one per instance
  const reported = useRef(false);
  const named = hasContent(props.children) || usable(props['aria-label']) || usable(props['aria-labelledby']);
  useEffect(() => {
    if (named || reported.current || isProduction()) return;
    reported.current = true;
    console.error(
      `${component}: the control has no accessible name. It has ${byAttributeOnly ? 'no non-blank aria-label or aria-labelledby' : 'no content and no non-blank aria-label or aria-labelledby'}. A screen reader announces it with no name (WCAG 2.4.4, 4.1.2).`,
    );
  }, [component, named, byAttributeOnly]);
}
