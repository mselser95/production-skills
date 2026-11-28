import { queryAllByRole, render } from '@testing-library/react';
import type { UserEvent } from '@testing-library/user-event';
import { createElement } from 'react';
import type { ReactElement } from 'react';
import { HANDLER_PROPS, INTERACTIVE_ROLES, NATIVE_INTERACTIVE_SELECTOR } from '../roles.ts';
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
 * One rendered example of one exported component in one state. Attributes the component owns are FOUND, not declared: after
 * the row renders, every `aria-*`, `disabled`, `type` or `role` attribute on the component's root that the caller did not pass
 * is owned, and the row is rendered again with the caller passing the opposite (`ownedFindings`). `overridable` lists the ones
 * a caller MAY change, each with its reason (a button's `type` is a default, so a caller can pass `submit`).
 */
export interface Row {
  readonly component: string;
  readonly state: string;
  readonly render: (spy: SpyFactory) => ReactElement;
  readonly overridable?: Readonly<Record<string, string>>;
}

/** The `on*` props a component declares itself (not the ones of the native element it extends). */
type CallbackKeys<P> = Extract<keyof P, `on${string}`>;
export type OwnCallbacks<P, Native> = CallbackKeys<Omit<P, keyof Native>>;

/**
 * A rows file lists, in `callbacks`, every callback prop a row passes a spy for. `declareCallbacks<Props, NativeProps>()([...])`
 * fails to COMPILE when the component declares an `on*` prop of its own that the list does not name, and when a name is not a
 * prop at all; test/rendered.test.tsx then checks that a row of that file really creates a spy named for each entry.
 */
export function declareCallbacks<P, Native>(): <const L extends readonly CallbackKeys<P>[]>(names: L, ...complete: [Exclude<OwnCallbacks<P, Native>, L[number]>] extends [never] ? [] : [missingASpyFor: Exclude<OwnCallbacks<P, Native>, L[number]>]) => L {
  return <const L extends readonly CallbackKeys<P>[]>(names: L, ..._complete: [Exclude<OwnCallbacks<P, Native>, L[number]>] extends [never] ? [] : [missingASpyFor: Exclude<OwnCallbacks<P, Native>, L[number]>]): L => names;
}

export interface RowModule {
  readonly rows: readonly Row[];
  readonly callbacks: readonly string[];
}

export function isRowModule(m: unknown): m is RowModule {
  if (typeof m !== 'object' || m === null) return false;
  const rows: unknown = Reflect.get(m, 'rows');
  const callbacks: unknown = Reflect.get(m, 'callbacks');
  return Array.isArray(callbacks) && callbacks.every((c): boolean => typeof c === 'string') && Array.isArray(rows) && rows.every((r): boolean => typeof r === 'object' && r !== null && typeof Reflect.get(r, 'component') === 'string' && typeof Reflect.get(r, 'state') === 'string' && typeof Reflect.get(r, 'render') === 'function');
}

/** Exported component names (a PascalCase function export of the index) that no row renders. */
export function uncoveredComponents(indexExports: Readonly<Record<string, unknown>>, rows: readonly Row[]): string[] {
  const covered = new Set(rows.map((r) => r.component));
  return Object.entries(indexExports)
    .filter(([name, value]) => /^[A-Z]/.test(name) && typeof value === 'function' && !covered.has(name))
    .map(([name]) => name)
    .sort();
}

const ROLE_SELECTOR = INTERACTIVE_ROLES.map((r) => `[role="${r}"]`).join(', ');
const INTERACTIVE = `${NATIVE_INTERACTIVE_SELECTOR}, ${ROLE_SELECTOR}`;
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

// ---- React's own bookkeeping on a DOM node: the props the element was rendered with, and its fiber. Keys carry a per-load
// random suffix (`__reactProps$k3j2...`), so they are found by prefix. A React release that renames them makes `hasReactKeys`
// false for a known element, and test/rendered.test.tsx turns RED on that instead of the handler check going quiet.
const PROPS_PREFIX = '__reactProps$';
const FIBER_PREFIX = '__reactFiber$';
const field = (o: unknown, k: string): unknown => (typeof o === 'object' && o !== null ? Reflect.get(o, k) : undefined);
const keyed = (el: Element, prefix: string): unknown => {
  const key = Object.keys(el).find((k) => k.startsWith(prefix));
  return key === undefined ? undefined : Reflect.get(el, key);
};
/** The props React rendered a host element with (`onClick` and the rest), or undefined when React left none on it. */
export function reactProps(el: Element): Readonly<Record<string, unknown>> | undefined {
  const v = keyed(el, PROPS_PREFIX);
  return typeof v === 'object' && v !== null ? Object.fromEntries(Object.entries(v)) : undefined;
}
/** True when React attached both of its keys to `el`: the precondition of every check that reads handlers or owned attributes. */
export function hasReactKeys(el: Element): boolean {
  return reactProps(el) !== undefined && keyed(el, FIBER_PREFIX) !== undefined;
}

/**
 * An interactive element: a native control, or an element with a widget role that a keyboard user can reach (it carries a
 * `tabindex`; `-1` is allowed for a roving tabindex). No exception: a handler on a wrapper for event delegation is a finding
 * too, because a keyboard user cannot reach what the wrapper does.
 */
export function isInteractiveElement(el: Element): boolean {
  if (el.matches(NATIVE_INTERACTIVE_SELECTOR)) return true;
  const role = el.getAttribute('role');
  return role !== null && INTERACTIVE_ROLES.includes(role) && el.hasAttribute('tabindex') && Number.isInteger(Number(el.getAttribute('tabindex')));
}

/**
 * The HANDLERS, not their effects: every element under `document.body` (portals included, labels included), with the props React
 * rendered it with. An element outside the interactive set that carries a click, mouse, pointer, key or touch handler is a
 * finding, and so is an element with a widget role that cannot take focus. Finds an internal-state toggle, a dialog scrim in a
 * portal and a clear icon inside a label, none of which a click probe that watches the row's own spies can see.
 */
export function handlerFindings(doc: Document): string[] {
  const out: string[] = [];
  const all = [...doc.body.querySelectorAll('*')];
  const withKeys = all.filter(hasReactKeys);
  // A node React did not create (the Testing Library container, a bare `document.body` child) has no keys; if NO node has them
  // while React rendered something, the check would be vacuous: say so.
  if (all.some((el) => el.parentElement !== doc.body) && withKeys.length === 0) return ["React's props key was not found on any element: the handler check cannot see anything"];
  for (const el of withKeys) {
    const role = el.getAttribute('role');
    if (role !== null && INTERACTIVE_ROLES.includes(role) && !el.matches(NATIVE_INTERACTIVE_SELECTOR) && !isInteractiveElement(el)) out.push(`role="${role}" on ${describeEl(el)} has no tabindex: it cannot take focus`);
    if (isInteractiveElement(el)) continue;
    const props = reactProps(el) ?? {};
    for (const name of HANDLER_PROPS) {
      if (typeof props[name] === 'function') out.push(`${name} on ${describeEl(el)}: a handler on an element that is not a button, link or form control (or a focusable element with a widget role)`);
    }
  }
  return out;
}

/** A component under test: a function component whose props are an object. */
export type AnyComponent = (props: Record<string, unknown>) => ReactElement | null;
const HOST_TAGS = new Set([5, 26, 27]);

/** Each DOM node that is the ROOT of `component` (its fiber is the nearest component fiber above it), with the props the caller passed. */
function componentRoots(container: HTMLElement, component: AnyComponent): { el: HTMLElement; props: Record<string, unknown> }[] {
  const out: { el: HTMLElement; props: Record<string, unknown> }[] = [];
  for (const el of container.querySelectorAll('*')) {
    if (!(el instanceof HTMLElement)) continue;
    for (let f = field(keyed(el, FIBER_PREFIX), 'return'); f !== undefined && f !== null; f = field(f, 'return')) {
      const tag = field(f, 'tag');
      if (typeof tag === 'number' && HOST_TAGS.has(tag)) break;
      if (field(f, 'type') === component) {
        const mp = field(f, 'memoizedProps');
        out.push({ el, props: typeof mp === 'object' && mp !== null ? Object.fromEntries(Object.entries(mp)) : {} });
        break;
      }
    }
  }
  return out;
}

const OWNABLE = /^(?:aria-.+|disabled|type|role)$/;
const opposite = (name: string, value: string): string | boolean => (name === 'disabled' ? false : name === 'type' ? (value === 'submit' ? 'button' : 'submit') : value === 'true' ? 'false' : value === 'false' ? 'true' : '__caller__');

/**
 * Attributes the component owns, found by looking: any `aria-*`, `disabled`, `type` or `role` attribute on the component's root
 * that the caller did not pass. The element is rendered again with the caller passing the opposite of each; the owned value
 * must still hold, unless the row says the attribute is `overridable` (with a reason). Nothing is declared by the row author
 * to be checked: dropping a lock from the component is what turns this RED.
 */
export function ownedFindings(element: ReactElement, component: AnyComponent, overridable: Readonly<Record<string, string>> = {}): string[] {
  const first = render(element);
  const roots = componentRoots(first.container, component);
  const plans = roots.flatMap((r, index) =>
    [...r.el.attributes].filter((a) => OWNABLE.test(a.name) && !(a.name in r.props)).map((a) => ({ index, props: r.props, name: a.name, value: a.value })),
  );
  first.unmount();
  const out: string[] = [];
  if (roots.length === 0) return [`no root element of the component was found in the rendered row (is the row rendering ${component.name}?)`];
  for (const p of plans) {
    const view = render(createElement(component, { ...p.props, [p.name]: opposite(p.name, p.value) }));
    const now = componentRoots(view.container, component)[p.index]?.el.getAttribute(p.name) ?? null;
    view.unmount();
    if (now !== p.value && overridable[p.name] === undefined) out.push(`${p.name} is ${JSON.stringify(now)} after a caller passed the opposite, but the component owns it in this state (${JSON.stringify(p.value)}): put the caller's props before the component's own attributes, or list ${p.name} as overridable with a reason`);
  }
  return out;
}
