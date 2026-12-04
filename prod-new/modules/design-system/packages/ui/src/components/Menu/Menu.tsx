import { useEffect, useId, useRef, useState } from 'react';
import type { ComponentPropsWithRef, KeyboardEvent, MouseEvent, ReactElement, ReactNode } from 'react';
import { cx } from '../../internal/cx.ts';
import { useMergedRef } from '../../internal/mergeRefs.ts';
import { useUnnamedReport } from '../../internal/name.ts';
import type { Named } from '../../internal/name.ts';
import './Menu.css';

/** One action in the menu. `id` is the item's key (unique in the list); `label` is its text and what type-ahead matches against. */
export interface MenuItem {
  readonly id: string;
  readonly label: string;
  /** Called when the item is activated (click, Enter or Space), after the menu has closed and focus is back on the trigger. Not called for a disabled item. */
  readonly onSelect: () => void;
  /** Focusable and announced as disabled (`aria-disabled`), never activated: it stays in the arrow-key order, as the Authoring Practices ask. */
  readonly disabled?: boolean;
}

/** The props that hand React a markup string to draw instead of children (found by their shape, so the type does not spell a sink). */
type RawMarkupProp = Extract<keyof ComponentPropsWithRef<'button'>, `${string}InnerHTML`>;

export type MenuProps<L extends string = string> = Omit<
  ComponentPropsWithRef<'button'>,
  'children' | RawMarkupProp | 'type' | 'role' | 'aria-haspopup' | 'aria-expanded' | 'aria-controls' | 'aria-owns' | 'aria-activedescendant'
> &
  Named<L> & {
    /** The trigger's content, and its accessible name unless `aria-label` or `aria-labelledby` gives one. */
    children?: ReactNode;
    /** The actions, in order. An empty list opens an empty menu. */
    items: readonly MenuItem[];
  };

type Landing = 'first' | 'last';

/** The rest props without any raw-markup prop (found by the same shape the type uses, so the source does not spell the sink): a cast cannot inject markup into the trigger. */
function withoutRawMarkup<T extends object>(props: T): T {
  const copy = Object.assign({}, props);
  for (const key of Object.keys(copy)) if (key.endsWith('InnerHTML')) Reflect.deleteProperty(copy, key);
  return copy;
}

/**
 * Menu button (Authoring Practices "Menu Button"), for ACTIONS: not navigation (use links) and not a choice kept in a field (use Select).
 * The trigger is a native button with `aria-haspopup="menu"`, `aria-expanded`, and `aria-controls` while open. The list is `role="menu"`
 * of `role="menuitem"` buttons, drawn only while open, absolutely positioned under the trigger (no popover API, no script positioning:
 * a menu inside an `overflow` clip is clipped). Focus moves with real focus (roving: every item has `tabindex="-1"`).
 * Keys on the trigger: Enter and Space (the native click) open on the first item; ArrowDown opens on the first, ArrowUp on the last.
 * In the menu: ArrowDown and ArrowUp wrap, Home and End go to the ends, a printable character moves to the next item whose label starts
 * with it (wrapping), Escape closes and focuses the trigger, Tab closes and lets focus go on from the trigger. Activating an item closes
 * the menu, focuses the trigger, then calls `onSelect`. A press outside the menu and the trigger closes it and leaves focus where it went.
 * The component owns `type`, `role`, `aria-haspopup`, `aria-expanded`, `aria-controls`; the caller's `onClick` and `onKeyDown` run first
 * and the menu does nothing for an event they cancel with `preventDefault`. `ref` reaches the trigger. With no content and no non-blank name it
 * still renders and reports once in development.
 */
export function Menu<L extends string = string>(props: MenuProps<L>): ReactElement;
export function Menu({ items, className, children, onClick, onKeyDown, ref, id, ...rest }: MenuProps): ReactElement {
  const [open, setOpen] = useState(false);
  const generated = useId();
  const triggerId = id ?? `${generated}-trigger`;
  const menuId = `${generated}-menu`;
  const triggerRef = useRef<HTMLButtonElement | null>(null);
  const rootRef = useRef<HTMLSpanElement | null>(null);
  const itemRefs = useRef<(HTMLButtonElement | null)[]>([]);
  const landing = useRef<Landing>('first');
  const mergedRef = useMergedRef(triggerRef, ref);
  useUnnamedReport('Menu', { children, 'aria-label': rest['aria-label'], 'aria-labelledby': rest['aria-labelledby'] });

  const focusItem = (index: number): void => {
    itemRefs.current[index]?.focus();
  };

  useEffect(() => {
    if (!open) return;
    focusItem(landing.current === 'last' ? items.length - 1 : 0);
    // only the moment of opening moves focus; a later change of the list must not steal it
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open]);

  useEffect(() => {
    if (!open) return;
    const doc = rootRef.current?.ownerDocument;
    if (doc === undefined) return;
    const onPress = (event: Event): void => {
      if (event.target instanceof Node && rootRef.current?.contains(event.target) !== true) setOpen(false);
    };
    doc.addEventListener('pointerdown', onPress);
    return () => doc.removeEventListener('pointerdown', onPress);
  }, [open]);

  const openOn = (where: Landing): void => {
    landing.current = where;
    setOpen(true);
  };
  const closeToTrigger = (): void => {
    setOpen(false);
    triggerRef.current?.focus();
  };

  const handleTriggerClick = (event: MouseEvent<HTMLButtonElement>): void => {
    onClick?.(event);
    if (event.defaultPrevented) return;
    if (open) setOpen(false);
    else openOn('first');
  };
  const handleTriggerKey = (event: KeyboardEvent<HTMLButtonElement>): void => {
    onKeyDown?.(event);
    if (event.defaultPrevented) return;
    if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      event.preventDefault();
      if (!open) openOn(event.key === 'ArrowDown' ? 'first' : 'last');
    } else if (event.key === 'Escape' && open) {
      event.preventDefault();
      setOpen(false);
    }
  };

  const handleMenuKey = (event: KeyboardEvent<HTMLDivElement>): void => {
    const count = items.length;
    const current = itemRefs.current.findIndex((node) => node !== null && node === node.ownerDocument.activeElement);
    const move = (index: number): void => {
      event.preventDefault();
      focusItem(index);
    };
    if (event.key === 'Escape') {
      event.preventDefault();
      closeToTrigger();
    } else if (event.key === 'Tab') {
      // no preventDefault: focus goes on from the trigger, the element the menu belongs to
      closeToTrigger();
    } else if (count === 0) {
      return;
    } else if (event.key === 'ArrowDown') move((current + 1) % count);
    else if (event.key === 'ArrowUp') move(current < 0 ? count - 1 : (current - 1 + count) % count);
    else if (event.key === 'Home') move(0);
    else if (event.key === 'End') move(count - 1);
    else if (event.key.length === 1 && event.key !== ' ' && !event.ctrlKey && !event.metaKey && !event.altKey) {
      const typed = event.key.toLowerCase();
      for (let step = 1; step <= count; step += 1) {
        const index = (Math.max(current, 0) + step) % count;
        if (items[index]?.label.toLowerCase().startsWith(typed) === true) {
          move(index);
          return;
        }
      }
    }
  };

  const activate = (item: MenuItem): void => {
    if (item.disabled === true) return;
    closeToTrigger();
    item.onSelect();
  };

  return (
    <span ref={rootRef} className="ds-menu">
      <button
        {...withoutRawMarkup(rest)}
        ref={mergedRef}
        id={triggerId}
        type="button"
        className={cx('ds-menu__trigger', className)}
        aria-haspopup="menu"
        aria-expanded={open}
        aria-controls={open ? menuId : undefined}
        role={undefined}
        aria-owns={undefined}
        aria-activedescendant={undefined}
        onClick={handleTriggerClick}
        onKeyDown={handleTriggerKey}
      >
        {children}
      </button>
      {open ? (
        <div id={menuId} role="menu" aria-labelledby={triggerId} className="ds-menu__list" onKeyDown={handleMenuKey}>
          {items.map((item, index) => (
            <button
              key={item.id}
              ref={(node) => {
                itemRefs.current[index] = node;
              }}
              type="button"
              role="menuitem"
              tabIndex={-1}
              aria-disabled={item.disabled === true ? true : undefined}
              className="ds-menu__item"
              onClick={() => activate(item)}
            >
              {item.label}
            </button>
          ))}
        </div>
      ) : null}
    </span>
  );
}
