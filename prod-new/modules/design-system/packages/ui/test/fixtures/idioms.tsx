// Test-only components: the idioms the README documents (a modal dialog in a portal, tabs, a listbox with an active descendant,
// a checkbox inside a label), each in its right form and, where a spread-order mistake is possible, in its wrong one. They are
// NOT exported from src/: test/composite.test.tsx renders them through the same checks a real component's rows go through.
import { createPortal } from 'react-dom';
import { useId, useState } from 'react';
import type { ComponentPropsWithRef, KeyboardEvent, ReactNode } from 'react';

export interface DialogProps extends Omit<ComponentPropsWithRef<'div'>, 'title' | 'ref'> {
  open: boolean;
  title: string;
  onClose: () => void;
}

/** Modal dialog in a portal. The scrim is a button; Escape is a key handler on the element with role="dialog"; focus moves into it. */
export function Dialog({ open, title, onClose, children, ...rest }: DialogProps) {
  const titleId = useId();
  if (!open) return null;
  const onKeyDown = (event: KeyboardEvent<HTMLDivElement>): void => {
    if (event.key === 'Escape') onClose();
  };
  return createPortal(
    <div className="ds-dialog-layer">
      <button type="button" tabIndex={-1} aria-label="Close dialog" className="ds-dialog__scrim" onClick={onClose} />
      <div
        {...rest}
        ref={(node) => node?.focus()}
        role="dialog"
        aria-modal="true"
        aria-labelledby={titleId}
        tabIndex={-1}
        onKeyDown={onKeyDown}
      >
        <h2 id={titleId}>{title}</h2>
        {children}
      </div>
    </div>,
    document.body,
  );
}

/** The spread-order mistake: the caller's props come AFTER the dialog's own attributes, on the inner panel (not the root). */
export function DialogSpreadLast({ open, title, onClose, children, ...rest }: DialogProps) {
  const titleId = useId();
  if (!open) return null;
  return createPortal(
    <div className="ds-dialog-layer">
      <button type="button" tabIndex={-1} aria-label="Close dialog" onClick={onClose} />
      <div role="dialog" aria-modal="true" aria-labelledby={titleId} tabIndex={-1} {...rest}>
        <h2 id={titleId}>{title}</h2>
        {children}
      </div>
    </div>,
    document.body,
  );
}

export type CheckboxProps = Omit<ComponentPropsWithRef<'input'>, 'children'> & { children: ReactNode };

/** A checkbox whose input sits inside a label wrapper: the caller's props land on the input, not on the root. */
export function Checkbox({ children, ...rest }: CheckboxProps) {
  return (
    <label className="ds-checkbox">
      <input {...rest} type="checkbox" />
      <span>{children}</span>
    </label>
  );
}

/** The spread-order mistake on the nested input. */
export function CheckboxSpreadLast({ children, ...rest }: CheckboxProps) {
  return (
    <label className="ds-checkbox">
      <input type="checkbox" {...rest} />
      <span>{children}</span>
    </label>
  );
}

export interface TabsProps extends ComponentPropsWithRef<'div'> {
  tabs: readonly { id: string; label: string; panel: ReactNode }[];
}

/** Tabs: a roving tabindex, arrow keys on the tablist (a key handler on a composite role). */
export function Tabs({ tabs, ...rest }: TabsProps) {
  const [index, setIndex] = useState(0);
  const base = useId();
  const onKeyDown = (event: KeyboardEvent<HTMLDivElement>): void => {
    const step = event.key === 'ArrowRight' ? 1 : event.key === 'ArrowLeft' ? -1 : 0;
    if (step === 0) return;
    const next = (index + step + tabs.length) % tabs.length;
    setIndex(next);
    event.currentTarget.querySelectorAll<HTMLElement>('[role="tab"]')[next]?.focus();
  };
  return (
    <div>
      <div {...rest} role="tablist" onKeyDown={onKeyDown}>
        {tabs.map((tab, i) => (
          <button key={tab.id} type="button" role="tab" id={`${base}-tab-${tab.id}`} aria-selected={i === index} aria-controls={`${base}-panel-${tab.id}`} tabIndex={i === index ? 0 : -1} onClick={() => setIndex(i)}>
            {tab.label}
          </button>
        ))}
      </div>
      {tabs.map((tab, i) => (
        <div key={tab.id} role="tabpanel" id={`${base}-panel-${tab.id}`} aria-labelledby={`${base}-tab-${tab.id}`} hidden={i !== index}>
          {tab.panel}
        </div>
      ))}
    </div>
  );
}

export interface ListboxProps extends Omit<ComponentPropsWithRef<'ul'>, 'children'> {
  options: readonly string[];
}

/** A listbox with an active descendant: DOM focus stays on the list; options need an id, no tabindex, and may take clicks. */
export function Listbox({ options, ...rest }: ListboxProps) {
  const [active, setActive] = useState<number | undefined>(undefined);
  const base = useId();
  const onKeyDown = (event: KeyboardEvent<HTMLUListElement>): void => {
    if (event.key === 'ArrowDown') setActive(Math.min((active ?? -1) + 1, options.length - 1));
    if (event.key === 'ArrowUp') setActive(Math.max((active ?? options.length) - 1, 0));
  };
  return (
    <ul {...rest} role="listbox" tabIndex={0} aria-activedescendant={active === undefined ? undefined : `${base}-${String(active)}`} onKeyDown={onKeyDown}>
      {options.map((option, i) => (
        <li key={option} role="option" id={`${base}-${String(i)}`} aria-selected={i === active} onClick={() => setActive(i)}>
          {option}
        </li>
      ))}
    </ul>
  );
}
