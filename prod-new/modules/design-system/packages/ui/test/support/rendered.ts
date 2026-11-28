import { queryAllByRole } from '@testing-library/react';
import type { UserEvent } from '@testing-library/user-event';
import type { ReactElement } from 'react';
import { roleOf } from './a11y.ts';

/** A callback the row hands to the component; the click probe watches every one a row creates. */
export interface Spy {
  (...args: unknown[]): void;
  readonly count: () => number;
  readonly reset: () => void;
}
export function makeSpy(): Spy {
  let n = 0;
  return Object.assign(
    (): void => {
      n++;
    },
    {
      count: (): number => n,
      reset: (): void => {
        n = 0;
      },
    },
  );
}
export type SpyFactory = (name: string) => Spy;

/**
 * One rendered example of one exported component in one state. `locked` names attributes the component itself owns in that
 * state (a busy button is `aria-disabled="true"` whatever the caller passes): `opposed` renders the same state with the
 * caller passing the opposite, and the locked values must still hold on `selector`.
 */
export interface Row {
  readonly component: string;
  readonly state: string;
  readonly render: (spy: SpyFactory) => ReactElement;
  readonly locked?: {
    readonly selector: string;
    readonly attrs: Readonly<Record<string, string>>;
    readonly opposed: (spy: SpyFactory) => ReactElement;
  };
}

export function isRowModule(m: unknown): m is { rows: readonly Row[] } {
  if (typeof m !== 'object' || m === null) return false;
  const rows: unknown = Reflect.get(m, 'rows');
  return Array.isArray(rows) && rows.every((r): boolean => typeof r === 'object' && r !== null && typeof Reflect.get(r, 'component') === 'string' && typeof Reflect.get(r, 'state') === 'string' && typeof Reflect.get(r, 'render') === 'function');
}

/** Exported component names (a PascalCase function export of the index) that no row renders. */
export function uncoveredComponents(indexExports: Readonly<Record<string, unknown>>, rows: readonly Row[]): string[] {
  const covered = new Set(rows.map((r) => r.component));
  return Object.entries(indexExports)
    .filter(([name, value]) => /^[A-Z]/.test(name) && typeof value === 'function' && !covered.has(name))
    .map(([name]) => name)
    .sort();
}

const NATIVE_INTERACTIVE = 'button, a[href], input:not([type="hidden"]), select, textarea, summary';
const INTERACTIVE_ROLES = ['button', 'link', 'checkbox', 'radio', 'switch', 'tab', 'menuitem', 'menuitemcheckbox', 'menuitemradio', 'option', 'slider', 'spinbutton', 'textbox', 'combobox', 'searchbox', 'treeitem'];
const ROLE_SELECTOR = INTERACTIVE_ROLES.map((r) => `[role="${r}"]`).join(', ');
const INTERACTIVE = `${NATIVE_INTERACTIVE}, ${ROLE_SELECTOR}`;
const describeEl = (el: Element): string => `<${el.localName}${el.className !== '' && typeof el.className === 'string' ? ` class="${el.className}"` : ''}>`;

/**
 * Mistakes visible in the RENDERED tree, whatever the source looked like: a positive `tabindex`, an autofocus (React moves focus
 * on mount and writes no attribute, so the focused element is read too), an `<img>` with no `alt`, and an element with an
 * interactive role or native interactive tag whose accessible name is empty.
 */
export function renderedFindings(root: HTMLElement): string[] {
  const out: string[] = [];
  for (const el of root.querySelectorAll('[tabindex]')) {
    if (Number(el.getAttribute('tabindex')) > 0) out.push(`tabindex ${el.getAttribute('tabindex') ?? ''} on ${describeEl(el)}: a positive tabindex reorders the page for keyboard users`);
  }
  for (const el of root.querySelectorAll('[autofocus]')) out.push(`autofocus on ${describeEl(el)}`);
  const active = root.ownerDocument.activeElement;
  if (active !== null && active !== root.ownerDocument.body && root.contains(active)) out.push(`autofocus: ${describeEl(active)} took focus on mount`);
  for (const el of root.querySelectorAll('img')) if (!el.hasAttribute('alt')) out.push(`${describeEl(el)} has no alt attribute (alt="" for a decorative image)`);
  for (const el of root.querySelectorAll(INTERACTIVE)) {
    if (!(el instanceof HTMLElement) || el.closest('[aria-hidden="true"]') !== null) continue;
    let role: string;
    try {
      role = roleOf(el);
    } catch {
      continue;
    }
    const named = queryAllByRole(root.ownerDocument.body, role, { name: /\S/, hidden: true });
    if (!named.includes(el)) out.push(`the ${role} ${describeEl(el)} has no accessible name`);
  }
  return out;
}

/**
 * Click every element that is not interactive and not inside something interactive, with a spy on every callback the row
 * created. A callback that fires means a handler sits on an element that is not a button, a link or a form control (a clickable
 * `<div>`, or interactivity on `onMouseDown` alone): a keyboard user cannot reach it. `user.click` presses pointer, mouse and
 * click events, so a handler on any of them shows. Returns the findings and how many elements it clicked.
 */
export async function clickProbe(root: HTMLElement, spies: readonly { name: string; spy: Spy }[], user: UserEvent): Promise<{ findings: string[]; clicked: number }> {
  const findings: string[] = [];
  let clicked = 0;
  const targets = [root, ...root.querySelectorAll('*')].filter((el): el is HTMLElement => el instanceof HTMLElement && el.closest(`${INTERACTIVE}, label`) === null);
  for (const el of targets) {
    if (!root.contains(el) && el !== root) continue;
    for (const s of spies) s.spy.reset();
    await user.click(el);
    clicked++;
    for (const s of spies) if (s.spy.count() > 0) findings.push(`a click on ${describeEl(el)} fired ${s.name}: a handler on an element that is not a button, link or form control`);
  }
  return { findings, clicked };
}

/** The locked attributes of a row hold when the caller passes the opposite. */
export function lockedFindings(root: HTMLElement, locked: NonNullable<Row['locked']>): string[] {
  const el = root.querySelector(locked.selector);
  if (el === null) return [`nothing matches ${locked.selector}`];
  const out: string[] = [];
  for (const [attr, want] of Object.entries(locked.attrs)) {
    if (el.getAttribute(attr) !== want) out.push(`${attr} is ${JSON.stringify(el.getAttribute(attr))} but the component owns it in this state (${JSON.stringify(want)}): a caller prop overrode it`);
  }
  return out;
}
