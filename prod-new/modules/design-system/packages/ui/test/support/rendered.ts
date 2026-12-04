import { queryAllByRole, render } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import type { UserEvent } from '@testing-library/user-event';
import { Children, createElement, isValidElement } from 'react';
import type { ReactElement, ReactNode } from 'react';
import { ACTIVE_DESCENDANT_CHILD_ROLES, COMPOSITE_ROLES, DIALOG_ROLES, HANDLER_PROPS, INTERACTIVE_ROLES, KEY_HANDLER_PROPS, NATIVE_INTERACTIVE_SELECTOR } from '../roles.ts';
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
 * One rendered example of one exported component in one state. Attributes the component owns are FOUND, not declared: the
 * component is rendered with a unique probe attribute as a prop, the element(s) that carry the probe are where the caller's
 * rest props land, and every `aria-*`, `disabled`, `type` or `role` attribute on them that the caller did not pass is owned; the
 * component is rendered again with the caller passing the opposite (`ownedFindings`). `overridable` names attributes a caller
 * MAY change; each must be a key of the rows file's `overridable` table for the component (declared once, with its reason, and
 * counted by the suite). `restLanding` declares a component that spreads rest props nowhere (`none`) or onto several elements
 * (`several`), with its reason; undeclared, either is a finding.
 */
export interface Row {
  readonly component: string;
  readonly state: string;
  readonly render: (spy: SpyFactory) => ReactElement;
  readonly overridable?: readonly string[];
  readonly restLanding?: { readonly allow: 'none' | 'several'; readonly reason: string };
}

/** Per component of a rows file: the attributes a caller may override, each with its reason. Declared ONCE, pinned by count. */
export type Overridable = Readonly<Record<string, Readonly<Record<string, string>>>>;

/**
 * The `on*` props a component declares itself: keys the native element has no prop for, and keys it has whose TYPE differs from
 * the native prop of the same name (a Tabs `onChange(index)` that replaces the native `onChange`). Non-`on*` function props
 * (`renderItem`, `filter`) are out of scope of this check.
 */
type CallbackKeys<P> = Extract<keyof P, `on${string}`>;
type Differs<A, B> = [A] extends [B] ? ([B] extends [A] ? never : true) : true;
export type OwnCallbacks<P, Native> = {
  [K in CallbackKeys<P>]: K extends keyof Native ? ([Differs<P[K], Native[K]>] extends [never] ? never : K) : K;
}[CallbackKeys<P>];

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
  readonly overridable: Overridable;
}

export function isRowModule(m: unknown): m is RowModule {
  if (typeof m !== 'object' || m === null) return false;
  const rows: unknown = Reflect.get(m, 'rows');
  const callbacks: unknown = Reflect.get(m, 'callbacks');
  const overridable: unknown = Reflect.get(m, 'overridable');
  const isTable = (v: unknown): boolean => typeof v === 'object' && v !== null && !Array.isArray(v) && Object.values(v).every((c) => typeof c === 'object' && c !== null && Object.values(c).every((reason) => typeof reason === 'string' && reason.trim() !== ''));
  return isTable(overridable) && Array.isArray(callbacks) && callbacks.every((c): boolean => typeof c === 'string') && Array.isArray(rows) && rows.every((r): boolean => typeof r === 'object' && r !== null && typeof Reflect.get(r, 'component') === 'string' && typeof Reflect.get(r, 'state') === 'string' && typeof Reflect.get(r, 'render') === 'function');
}

/** Exported component names (a PascalCase function export of the index) that no row renders. */
export function uncoveredComponents(indexExports: Readonly<Record<string, unknown>>, rows: readonly Row[]): string[] {
  const covered = new Set(rows.map((r) => r.component));
  return Object.entries(indexExports)
    .filter(([name, value]) => /^[A-Z]/.test(name) && typeof value === 'function' && !covered.has(name))
    .map(([name]) => name)
    .sort();
}

const DIALOG_SELECTOR = DIALOG_ROLES.map((r) => `[role="${r}"]`).join(', ');
const COMPOSITE_SELECTOR = COMPOSITE_ROLES.map((r) => `[role="${r}"]`).join(', ');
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
  // Authoring Practices ("Dialog (Modal)"): focus MOVES INTO a dialog when it opens, so that is not an autofocus mistake.
  if (active !== null && active !== root.ownerDocument.body && root.contains(active) && active.closest(DIALOG_SELECTOR) === null) out.push(`autofocus: ${describeEl(active)} took focus on mount`);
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
 * A composite container that manages focus itself (Authoring Practices, "Managing focus in composites using
 * aria-activedescendant"): an element with a composite role that is focusable (`tabindex="0"`) and carries
 * `aria-activedescendant`. The prop counts even when its value is undefined ("nothing active yet"): React writes no attribute then.
 */
export function managesFocus(el: Element): boolean {
  const role = el.getAttribute('role');
  if (role === null || !COMPOSITE_ROLES.includes(role) || el.getAttribute('tabindex') !== '0') return false;
  return el.hasAttribute('aria-activedescendant') || 'aria-activedescendant' in (reactProps(el) ?? {});
}

/**
 * The HANDLERS, not their effects: every element under `document.body` (portals included, labels included), with the props React
 * rendered it with. An element outside the interactive set that carries a click, mouse, pointer, key, touch, drag or hover
 * handler is a finding, and so is an element with a widget role that cannot take focus. Finds an internal-state toggle, a dialog
 * scrim in a portal and a clear icon inside a label, none of which a click probe that watches the row's own spies can see.
 * Composite widgets (Authoring Practices): an element with a composite role (`COMPOSITE_ROLES`) may carry KEY handlers only;
 * under a container that manages focus with `aria-activedescendant` (`managesFocus`), the widget-role children need no tabindex,
 * may carry any handler and each needs an `id`, and the container's `aria-activedescendant` must name a descendant.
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
    if (managesFocus(el)) {
      const active = el.getAttribute('aria-activedescendant');
      if (active !== null && active !== '' && ![...el.querySelectorAll('[id]')].some((d) => d.id === active)) out.push(`aria-activedescendant="${active}" on ${describeEl(el)} names no descendant: it must be the id of one of its children`);
    }
    const container = role !== null && ACTIVE_DESCENDANT_CHILD_ROLES.includes(role) ? (el.parentElement?.closest(COMPOSITE_SELECTOR) ?? null) : null;
    if (container !== null && managesFocus(container)) {
      if ((el.getAttribute('id') ?? '') === '') out.push(`role="${role ?? ''}" on ${describeEl(el)} has no id: its container ${describeEl(container)} manages focus with aria-activedescendant and points at it by id`);
      continue;
    }
    if (role !== null && INTERACTIVE_ROLES.includes(role) && !el.matches(NATIVE_INTERACTIVE_SELECTOR) && !isInteractiveElement(el)) out.push(`role="${role}" on ${describeEl(el)} has no tabindex: it cannot take focus (or put it under a focusable container with aria-activedescendant, whose children need an id instead)`);
    if (isInteractiveElement(el)) continue;
    const props = reactProps(el) ?? {};
    const composite = role !== null && COMPOSITE_ROLES.includes(role);
    for (const name of HANDLER_PROPS) {
      if (typeof props[name] !== 'function') continue;
      if (composite && KEY_HANDLER_PROPS.includes(name)) continue;
      out.push(`${name} on ${describeEl(el)}: ${composite ? `a pointer or click handler on a composite container (role="${role ?? ''}"): only key handlers reach it` : 'a handler on an element that is not a button, link or form control (or a focusable element with a widget role)'}`);
    }
  }
  return out;
}

/** A component under test: a function component whose props are an object. */
export type AnyComponent = (props: Record<string, unknown>) => ReactElement | null;
const HOST_TAGS = new Set([5, 26, 27]);

/** The caller's props of every INSTANCE of `component` under `base`: its host nodes (portals included) are found through their fibers. */
function instancesOf(base: HTMLElement, component: AnyComponent): Record<string, unknown>[] {
  const out: Record<string, unknown>[] = [];
  const seen = new Set<unknown>();
  for (const el of base.querySelectorAll('*')) {
    for (let f = field(keyed(el, FIBER_PREFIX), 'return'); f !== undefined && f !== null; f = field(f, 'return')) {
      const tag = field(f, 'tag');
      if (typeof tag === 'number' && HOST_TAGS.has(tag)) break;
      if (field(f, 'type') === component) {
        if (seen.has(f) || seen.has(field(f, 'alternate'))) break;
        seen.add(f);
        const mp = field(f, 'memoizedProps');
        out.push(typeof mp === 'object' && mp !== null ? Object.fromEntries(Object.entries(mp)) : {});
        break;
      }
    }
  }
  return out;
}

const OWNABLE = /^(?:aria-.+|disabled|type|role)$/;
const REFERENCE_ATTRS = /^aria-(?:labelledby|describedby|controls|owns|activedescendant|details|errormessage|flowto)$/;
const opposite = (name: string, value: string): string | boolean => (name === 'disabled' ? false : name === 'type' ? (value === 'submit' ? 'button' : 'submit') : value === 'true' ? 'false' : value === 'false' ? 'true' : '__caller__');
/** The unique attribute a probe render passes as a prop: the element(s) that carry it are where the component spreads the caller's rest props. */
export const PROBE = 'data-ds-probe';

/**
 * Attributes the component owns, found by looking. Each instance of the component in the row is rendered with a probe attribute
 * as a prop; the elements carrying it are where `{...rest}` lands (a Dialog's inner panel, a Checkbox's input inside a label
 * wrapper, a portal's content, not just the root). A component that spreads rest nowhere or onto several elements is a finding
 * unless the row declares it (`restLanding`). On each such element, any `aria-*`, `disabled`, `type` or `role` attribute the
 * caller did not pass is owned: the component is rendered again with the caller passing the opposite of each, and the owned value
 * must still hold, unless the attribute is `overridable` (with a reason, in the rows file). Dropping a lock from the component,
 * or spreading rest after it, is what turns this RED.
 */
export function ownedFindings(element: ReactElement, component: AnyComponent, overridable: Readonly<Record<string, string>> = {}, restLanding?: Row['restLanding']): string[] {
  const first = render(element);
  const found = instancesOf(first.baseElement, component);
  first.unmount();
  if (found.length === 0) return [`no root element of the component was found in the rendered row (is the row rendering ${component.name}?)`];
  const out: string[] = [];
  for (const props of found) {
    const probe = render(createElement(component, { ...props, [PROBE]: '1' }));
    const targets = [...probe.baseElement.querySelectorAll(`[${PROBE}]`)];
    const plans = targets.flatMap((t, index) => [...t.attributes].filter((a) => OWNABLE.test(a.name) && !(a.name in props)).map((a) => ({ index, name: a.name, value: a.value })));
    probe.unmount();
    if (targets.length === 0 && restLanding?.allow !== 'none') out.push(`${component.name} spreads the caller's rest props onto no element (the probe attribute ${PROBE} appeared nowhere): spread them onto the element a caller means, or declare restLanding: none with a reason`);
    if (targets.length > 1 && restLanding?.allow !== 'several') out.push(`${component.name} spreads the caller's rest props onto ${String(targets.length)} elements: spread them once, or declare restLanding: several with a reason`);
    for (const p of plans) {
      const view = render(createElement(component, { ...props, [PROBE]: '1', [p.name]: opposite(p.name, p.value) }));
      const now = view.baseElement.querySelectorAll(`[${PROBE}]`)[p.index]?.getAttribute(p.name) ?? null;
      view.unmount();
      const opp = String(opposite(p.name, p.value));
      // An attribute that points at an element (`aria-labelledby`) holds a generated id (`useId`) that is different on every
      // mount: it holds when the caller's value did not win and the attribute is still there.
      const held = now === p.value || (REFERENCE_ATTRS.test(p.name) && now !== null && now !== opp);
      if (!held && overridable[p.name] === undefined) out.push(`${p.name} is ${JSON.stringify(now)} after a caller passed the opposite, but the component owns it in this state (${JSON.stringify(p.value)}): put the caller's props before the component's own attributes, or list ${p.name} as overridable with a reason`);
    }
  }
  return out;
}

/** A spy factory that remembers every spy, for the click probe. */
export function spyBag(): { factory: SpyFactory; all: { name: string; spy: Spy }[] } {
  const all: { name: string; spy: Spy }[] = [];
  return {
    all,
    factory: (name) => {
      const spy = makeSpy();
      all.push({ name, spy });
      return spy;
    },
  };
}

/** Everything the rendered checks say about one rendered example: the tree, the handler walk and the click probe. */
export async function renderedCheck(make: Row['render']): Promise<string[]> {
  const { factory, all } = spyBag();
  const user = userEvent.setup();
  const view = render(make(factory));
  const found = renderedFindings(document.body);
  found.push(...handlerFindings(document));
  found.push(...(await clickProbe(view.container, all, user)).findings);
  return found;
}

const MARKER = 'data-row-content';
/**
 * The ONE pinned set of container components: a row of one of these may put a control of the CALLER's own inside the component and
 * mark it `data-row-content` (the exemption from the interactivity rules). A marker in a row of any other component is a finding
 * (`rowMarkerFindings`), and a test pins this list, so a new exemption is a visible edit.
 */
export const CONTAINER_COMPONENTS: readonly string[] = ['AppBar', 'Card', 'EmptyState'];

/**
 * The ONE pinned set of components a caller's marked content (`data-row-content`) may be built from: the package's own control a consumer would
 * put inside a container, here Button. Such a component is exempt from the CONTAINER row's interactivity rules because its own rows file already
 * runs every rule on it; any other component inside a marked element stays a finding (it would be hidden with no rows of its own). A test pins
 * this list, so a new exemption is a visible edit.
 */
export const CONTENT_COMPONENTS: readonly string[] = ['Button'];

/** A tabindex that is an integer, or null (absent, empty, `1.5`, `x`: the browser ignores those). */
function tabindexOf(el: Element): number | null {
  const tab = el.getAttribute('tabindex');
  if (tab === null || tab.trim() === '') return null;
  const n = Number(tab);
  return Number.isInteger(n) ? n : null;
}

/** `contenteditable` takes the caret: present and not `false` (the empty string and `true` and `plaintext-only` all edit). */
function isEditable(el: Element): boolean {
  const v = el.getAttribute('contenteditable');
  return v !== null && v.trim().toLowerCase() !== 'false';
}

/**
 * An element that is a control by what it IS, enabled or not: a native interactive element, an editable region, or anything with a
 * `tabindex` of 0 or more. An integer `tabindex` decides alone (`-1` is focusable by script only, so it does not count, native or not).
 * The interactivity of a COMPONENT is read from this and not from `keyboardFocusable`: a disabled button is still a button.
 */
export function isControl(el: Element): boolean {
  const n = tabindexOf(el);
  if (n !== null) return n >= 0;
  return el.matches(NATIVE_INTERACTIVE_SELECTOR) || isEditable(el);
}

/** A keyboard user can reach the element now: a control that is not `:disabled` (a disabled control is not in the tab order, even with a `tabindex`). Walks the focus ring. */
export function keyboardFocusable(el: Element): boolean {
  return !el.matches(':disabled') && isControl(el);
}

/** Renders every row and calls `visit` with each element the rule counts (not the ones a CONTAINER row marks `data-row-content`, nor what is inside them); stops early when `visit` returns true. */
function eachElement(rows: readonly Row[], keep: (el: Element) => boolean, visit: (el: Element, row: Row) => boolean | void): void {
  for (const row of rows) {
    const view = render(row.render(spyBag().factory));
    const container = CONTAINER_COMPONENTS.includes(row.component);
    let stop = false;
    for (const el of view.container.querySelectorAll('*')) {
      if ((container && el.closest(`[${MARKER}]`) !== null) || !keep(el)) continue;
      if (visit(el, row) === true) {
        stop = true;
        break;
      }
    }
    view.unmount();
    if (stop) return;
  }
}
const eachFocusable = (rows: readonly Row[], visit: (el: Element, row: Row) => boolean | void): void => eachElement(rows, keyboardFocusable, visit);

/**
 * Whether a component is interactive, decided from what it RENDERS and not from its source text: true when any of its rows renders
 * a control (`isControl`), DISABLED OR NOT. A source recogniser has holes in both directions (a quoted key, a wrapped component); the
 * rendered tree has none of those. The focus-ring rule and the accessible-name rule hang on this, so a rows file with only disabled
 * rows must not drop out of them (`noEnabledRow` is the finding for that file).
 * A row of a CONTAINER component (`CONTAINER_COMPONENTS`) that puts a control of its OWN inside the component (a button as a card's
 * child: the caller's content, not the component's) marks it `data-row-content`; that element and what is inside it are not counted.
 * A forgotten mark fails safe: the component then reads as interactive and the focus-ring rule names it.
 */
export function rendersInteractive(rows: readonly Row[]): boolean {
  let found = false;
  eachElement(rows, isControl, () => (found = true));
  return found;
}

/** Findings when the rows render controls and none of them is enabled: the default state is missing, and only a disabled one is ever walked. */
export function noEnabledRow(rows: readonly Row[]): string[] {
  if (!rendersInteractive(rows)) return [];
  let enabled = false;
  eachFocusable(rows, () => (enabled = true));
  return enabled ? [] : ['no enabled row: every control the rows render is disabled, so the default state is missing (add the plain row)'];
}

type Walk = { readonly type: unknown; readonly props: Record<string, unknown> };
const isWalkable = (n: unknown): n is Walk => isValidElement(n);
const nameOf = (type: unknown): string => (typeof type === 'function' ? type.name : typeof type === 'object' && type !== null && 'displayName' in type && typeof type.displayName === 'string' ? type.displayName : '?');

/**
 * Where the `data-row-content` marker may appear. It is honoured only on a HOST element the rows file passes as children of a
 * component in `CONTAINER_COMPONENTS` (found by walking the elements the row returns, not the DOM), and that element may hold no
 * component of its own: a marker passed as a PROP to a component lands on the component's own element and would hide it from the
 * focus-ring and accessible-name rules, and a marked wrapper around a component would hide that one (except a `CONTENT_COMPONENTS` one: its own
 * rows run every rule on it). Anything else is a finding,
 * also a marker that reaches the DOM by another road (a different prop, a spread).
 */
export function rowMarkerFindings(rows: readonly Row[]): string[] {
  const out: string[] = [];
  for (const row of rows) {
    const container = CONTAINER_COMPONENTS.includes(row.component);
    let marked = 0;
    const walk = (node: ReactNode, inRow: boolean, inMarked: boolean): void => {
      for (const child of Children.toArray(node)) {
        if (!isWalkable(child)) continue;
        const has = MARKER in child.props;
        const host = typeof child.type === 'string';
        if (has && !host) out.push(`${row.state}: ${MARKER} is passed as a prop to <${nameOf(child.type)}>: it lands on the component's own element, where it would hide it`);
        else if (has && !container) out.push(`${row.state}: ${MARKER} in a row of ${row.component}, which is not a container component (${CONTAINER_COMPONENTS.join(', ')}); a container is added to CONTAINER_COMPONENTS in test/support/rendered.ts`);
        else if (has && !inRow) out.push(`${row.state}: ${MARKER} on an element that is not inside ${row.component}'s children`);
        else if (has) marked += 1;
        if (!host && !has && inMarked && !CONTENT_COMPONENTS.includes(nameOf(child.type))) out.push(`${row.state}: a component (<${nameOf(child.type)}>) inside a ${MARKER} element would be hidden with it`);
        walk(child.props['children'] as ReactNode, inRow || (!host && nameOf(child.type) === row.component), inMarked || has);
      }
    };
    walk(row.render(spyBag().factory), false, false);
    const view = render(row.render(spyBag().factory));
    const inDom = view.container.querySelectorAll(`[${MARKER}]`).length;
    view.unmount();
    if (inDom !== marked) out.push(`${row.state}: ${String(inDom)} element(s) carry ${MARKER} in the DOM and ${String(marked)} are children the row passes: the rest arrived another way`);
  }
  return out;
}

/**
 * The focusable elements the rows render that no focus-ring target matches (`targets` are compound selectors, see `focusRingTargets`
 * in test/css.ts), as `<state>: <tag class>`. A component may draw its ring through the component it renders (an icon button is a
 * Button), so the targets come from every stylesheet, and what has to hold is that EVERY focusable element it renders has one.
 */
export function focusableWithoutRing(rows: readonly Row[], targets: readonly string[]): string[] {
  const out: string[] = [];
  eachFocusable(rows, (el, row) => {
    if (!targets.some((t) => el.matches(t))) out.push(`${row.state}: <${el.tagName.toLowerCase()} class="${el.getAttribute('class') ?? ''}">`);
  });
  return out;
}
