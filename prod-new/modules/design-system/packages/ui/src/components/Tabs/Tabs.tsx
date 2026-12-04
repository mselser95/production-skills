import { useEffect, useId, useRef, useState } from 'react';
import type { ComponentPropsWithRef, FocusEvent, KeyboardEvent, ReactElement, ReactNode } from 'react';
import { cx } from '../../internal/cx.ts';
import { isProduction } from '../../internal/devReport.ts';
import { useUnnamedReport } from '../../internal/name.ts';
import type { NamedByAttribute } from '../../internal/name.ts';
import './Tabs.css';

/** The two layouts of the tab list, which also pick the arrow keys: Left / Right (default) or Up / Down. */
export const TABS_ORIENTATIONS = ['horizontal', 'vertical'] as const;
export type TabsOrientation = (typeof TABS_ORIENTATIONS)[number];

/** How a tab is activated: `automatic` (default) selects it when it takes focus, `manual` only on Enter, Space or a click. */
export const TABS_ACTIVATIONS = ['automatic', 'manual'] as const;
export type TabsActivation = (typeof TABS_ACTIVATIONS)[number];

export interface TabItem {
  /** The tab's identity: what `value`, `defaultValue` and `onValueChange` carry. Unique within the list. */
  value: string;
  /** The tab's visible text, and the accessible name of both the tab and its panel. */
  label: ReactNode;
  /** The panel shown while this tab is selected. */
  panel: ReactNode;
  /** Natively disabled: not focusable, not selectable, skipped by the arrow keys. */
  disabled?: boolean;
}

export type TabsProps<L extends string = string> = Omit<ComponentPropsWithRef<'div'>, 'role' | 'children' | 'defaultValue' | 'onChange' | 'aria-orientation'> &
  NamedByAttribute<L> & {
    /** The tabs, in order. */
    tabs: readonly TabItem[];
    /** The selected tab's value, CONTROLLED: give `onValueChange` too. */
    value?: string;
    /** The initially selected tab's value, UNCONTROLLED. Without it (or with a value no enabled tab has) the first enabled tab is selected. */
    defaultValue?: string;
    /** Called with the value of the tab that was just activated, never with the value that is already selected. */
    onValueChange?: (value: string) => void;
    /** `horizontal` (default) or `vertical`. Anything else (a cast) falls back to `horizontal`. */
    orientation?: TabsOrientation;
    /** `automatic` (default) or `manual`. Anything else (a cast) falls back to `automatic`. */
    activation?: TabsActivation;
  };

/**
 * The Authoring Practices "Tabs" pattern. A `div role="tablist"` (named by `aria-label` or `aria-labelledby`, which the types require) of
 * native `<button role="tab">` elements, each tied by `aria-controls` / `aria-labelledby` to a `role="tabpanel"` that it names. Exactly one
 * tab is in the tab order (roving `tabindex`: the focused tab, else the selected one); the arrow keys along the orientation (reversed in a
 * right-to-left list) move focus to the next or previous ENABLED tab and wrap, Home and End go to the first and last. `automatic` selects on
 * focus; `manual` selects on Enter, Space or a click (the button's own behaviour). Every panel is rendered; the unselected ones are `hidden`.
 * The component owns `role`, `aria-orientation`, `aria-label`'s and `aria-labelledby`'s placement and every id; the caller's other props
 * (and `ref`, `className`) land on the tablist, and its `onKeyDown` runs first and can cancel the component's. The selected panel always has
 * `tabIndex` 0: the Authoring Practices ask for it only when the panel has no focusable content first, which a component holding arbitrary
 * content cannot know. A switch between controlled and uncontrolled is reported once per direction in development.
 */
export function Tabs<L extends string = string>(props: TabsProps<L>): ReactElement;
export function Tabs({ tabs, value, defaultValue, onValueChange, orientation, activation, className, onKeyDown, ref, ...rest }: TabsProps): ReactElement {
  useUnnamedReport('Tabs', { 'aria-label': rest['aria-label'], 'aria-labelledby': rest['aria-labelledby'] }, true);
  const base = useId();
  const layout = TABS_ORIENTATIONS.find((o) => o === orientation) ?? 'horizontal';
  const mode = TABS_ACTIVATIONS.find((a) => a === activation) ?? 'automatic';
  const [own, setOwn] = useState<string | undefined>(defaultValue);
  const [focused, setFocused] = useState<string | undefined>(undefined);
  const tabRefs = useRef<(HTMLButtonElement | null)[]>([]);
  const enabled = tabs.filter((tab) => tab.disabled !== true);
  const controlled = value !== undefined;
  // While controlled the component's own state FOLLOWS `value` (adjusting state while rendering), so a list that becomes uncontrolled keeps the
  // LAST controlled value as its selection. A switch is reported once per direction in development (console.error, never throws).
  if (controlled && own !== value) setOwn(value);
  const wasControlled = useRef(controlled);
  const switchReported = useRef({ toUncontrolled: false, toControlled: false });
  useEffect(() => {
    if (wasControlled.current === controlled) return;
    const direction = controlled ? 'toControlled' : 'toUncontrolled';
    wasControlled.current = controlled;
    if (switchReported.current[direction] || isProduction()) return;
    switchReported.current[direction] = true;
    console.error(
      controlled
        ? 'Tabs changed from uncontrolled to controlled: `value` was undefined and is now set. Decide between `value` and `defaultValue` for the life of the list.'
        : 'Tabs changed from controlled to uncontrolled: `value` was set and is now undefined. The list keeps its last controlled value as its selection.',
    );
  }, [controlled]);
  const wanted = controlled ? value : own;
  const selected = enabled.find((tab) => tab.value === wanted) ?? enabled[0];
  const stop = enabled.find((tab) => tab.value === focused) ?? selected;
  const activate = (next: string): void => {
    // Compared with what the caller holds, not with what is shown: a `value` that names no enabled tab shows the first enabled tab, and a
    // click on it must still report, so the caller can recover.
    if (next === wanted) return;
    if (value === undefined) setOwn(next);
    onValueChange?.(next);
  };
  const handleKeyDown = (event: KeyboardEvent<HTMLDivElement>): void => {
    onKeyDown?.(event);
    if (event.defaultPrevented) return;
    const at = tabs.findIndex((_, i) => tabRefs.current[i] === event.target);
    if (at < 0) return;
    const rtl = layout === 'horizontal' && getComputedStyle(event.currentTarget).direction === 'rtl';
    const forward = layout === 'vertical' ? 'ArrowDown' : rtl ? 'ArrowLeft' : 'ArrowRight';
    const backward = layout === 'vertical' ? 'ArrowUp' : rtl ? 'ArrowRight' : 'ArrowLeft';
    const here = enabled.findIndex((tab) => tab === tabs[at]);
    const last = enabled.length - 1;
    const target = event.key === forward ? enabled[here >= last ? 0 : here + 1] : event.key === backward ? enabled[here <= 0 ? last : here - 1] : event.key === 'Home' ? enabled[0] : event.key === 'End' ? enabled[last] : undefined;
    if (target === undefined) return;
    event.preventDefault();
    tabRefs.current[tabs.indexOf(target)]?.focus();
    if (mode === 'automatic') activate(target.value);
  };
  const handleBlur = (event: FocusEvent<HTMLButtonElement>): void => {
    // Focus left the list: the tab stop goes back to the selected tab (it stays on the focused one while focus moves between tabs).
    if (!(event.relatedTarget instanceof Node) || !event.currentTarget.parentElement?.contains(event.relatedTarget)) setFocused(undefined);
  };
  return (
    <div className={`ds-tabs ds-tabs--${layout}`}>
      <div {...rest} ref={ref} className={cx('ds-tabs__list', className)} role="tablist" aria-orientation={layout} onKeyDown={handleKeyDown}>
        {tabs.map((tab, i) => (
          <button
            key={tab.value}
            ref={(node) => {
              tabRefs.current[i] = node;
            }}
            type="button"
            role="tab"
            id={`${base}-tab-${String(i)}`}
            className="ds-tabs__tab"
            aria-selected={tab === selected}
            aria-controls={`${base}-panel-${String(i)}`}
            tabIndex={tab === stop ? 0 : -1}
            disabled={tab.disabled === true}
            onClick={() => {
              activate(tab.value);
            }}
            onFocus={() => {
              setFocused(tab.value);
            }}
            onBlur={handleBlur}
          >
            {tab.label}
          </button>
        ))}
      </div>
      {tabs.map((tab, i) => (
        <div key={tab.value} role="tabpanel" id={`${base}-panel-${String(i)}`} className="ds-tabs__panel" aria-labelledby={`${base}-tab-${String(i)}`} hidden={tab !== selected} tabIndex={tab === selected ? 0 : undefined}>
          {tab.panel}
        </div>
      ))}
    </div>
  );
}
