import type { Page } from '@playwright/test';
import { contrast } from './contrast.ts';
import type { Rgba } from './contrast.ts';

// What the specs measure, in the page itself: rendered geometry (bounding rectangles) and computed style, never a class name or a source
// file. Each probe is one `page.evaluate` that returns plain data; the verdict functions below are pure (the unit tests feed them numbers).
// The row is the one `<main>` of the gallery page.

export interface Box {
  readonly left: number;
  readonly right: number;
  readonly top: number;
  readonly bottom: number;
}

// ---- focus ring (WCAG 2.4.7 focus visible, 1.4.11 non-text contrast)

export interface Ring {
  readonly kind: 'outline' | 'shadow';
  readonly where: string;
  readonly width: number;
  readonly area: number;
  readonly visible: boolean;
  readonly changed: boolean;
  readonly fg: Rgba;
  readonly bg: Rgba;
}
export interface FocusStop {
  readonly desc: string;
  readonly inRow: boolean;
  readonly rings: readonly Ring[];
}

/** One focusable-looking control of the row, as the page reports it (plain data: the plan below is a pure function of a list of these, in document order). */
export interface PlanControl {
  /** `<input type="radio">`. */
  readonly radio: boolean;
  /** The radio's `name` ('' for a control with none, and for every non-radio). */
  readonly name: string;
  /** The form owner of a radio, as a number the page assigns per form element; null: no form. Two radios share a group only when name AND owner are equal. */
  readonly owner: number | null;
  readonly checked: boolean;
  /** Not disabled, tab-indexed (>= 0) and rendered: what Tab can reach. */
  readonly enabled: boolean;
}

/** A keyboard stop: the control indices (into the plan's list) it covers, and for a radio group the ORDER the arrow key visits them in, starting at where Tab lands. */
export interface PlanStop {
  /** Every enabled member: one index for a plain control, every enabled radio of the group for a radio group. */
  readonly members: readonly number[];
  /** Radios only (else empty): the members in the order Tab, then ArrowDown, visits them: the landing radio first, then the rest in document order, wrapping round. */
  readonly walk: readonly number[];
}

/**
 * The keyboard as the platform models it. A stop is what Tab reaches: every enabled focusable control, EXCEPT that a radio group counts once: enabled radios with the same
 * non-empty `name` and the same form owner are ONE Tab stop (HTML standard, radio button group; ARIA Authoring Practices, radio group: Tab enters the group, the arrow keys
 * move inside it), and a radio with no name is its own group. Tab lands on the CHECKED radio of the group, or on the first when none is checked; the stop sits at that radio's
 * place in the document. The walk after landing is the arrow key's: ArrowDown moves to the NEXT enabled radio of the group (a disabled one is skipped) and wraps from the last to the
 * first, so starting at the landing radio, `walk` lists every enabled radio exactly once. ArrowDown (and ArrowUp) are direction-independent: only the left and right arrows swap
 * under right-to-left text, which is why the walk uses the block-direction key.
 */
export function planStops(controls: readonly PlanControl[]): PlanStop[] {
  interface Open { radio: boolean; members: number[] }
  const opened: Open[] = [];
  const byKey = new Map<string, Open>();
  controls.forEach((c, i) => {
    if (!c.enabled) return;
    if (!c.radio) {
      opened.push({ radio: false, members: [i] });
      return;
    }
    const key = c.name === '' ? null : JSON.stringify([c.owner, c.name]);
    const group = key === null ? undefined : byKey.get(key);
    if (group !== undefined) {
      group.members.push(i);
      return;
    }
    const fresh: Open = { radio: true, members: [i] };
    opened.push(fresh);
    if (key !== null) byKey.set(key, fresh);
  });
  const stops = opened.map((o): PlanStop => {
    if (!o.radio) return { members: o.members, walk: [] };
    const landing = o.members.find((m) => controls[m]?.checked === true) ?? o.members[0] ?? -1;
    const at = o.members.indexOf(landing);
    return { members: o.members, walk: [...o.members.slice(at), ...o.members.slice(0, at)] };
  });
  // Tab order is document order: a radio group's stop is at its landing radio.
  const place = (s: PlanStop): number => s.walk[0] ?? s.members[0] ?? 0;
  return stops.sort((x, y) => place(x) - place(y));
}

/**
 * The keyboard stops of the row (see `planStops`), and the style of every element BEFORE any focus (kept in the page). A radio is compared with a different base,
 * taken by `selectedBase` once focus is ON it: an arrow key moves the selection as well as focus, and a style that follows the selection is not a focus indicator. The controls are kept in the page for `focusedControl`.
 */
export async function focusPlan(page: Page): Promise<PlanStop[]> {
  const controls = await page.evaluate((): PlanControl[] => {
    const root = document.querySelector('main') ?? document.body;
    const sig = (e: Element): string => {
      const c = getComputedStyle(e);
      return [c.outlineStyle, c.outlineWidth, c.outlineColor, c.outlineOffset, c.boxShadow].join('|');
    };
    const base = new Map<Element, string>();
    for (const e of [root, ...root.querySelectorAll('*')]) base.set(e, sig(e));
    const w = window as unknown as { __ringBase: Map<Element, string>; __controls: HTMLElement[] };
    w.__ringBase = base;
    w.__controls = [...root.querySelectorAll<HTMLElement>('button, a[href], input:not([type="hidden"]), select, textarea, [tabindex]')];
    const forms = new Map<Element, number>();
    return w.__controls.map((e): PlanControl => {
      const radio = e instanceof HTMLInputElement && e.type === 'radio';
      let owner: number | null = null;
      if (radio && e.form !== null) {
        if (!forms.has(e.form)) forms.set(e.form, forms.size);
        owner = forms.get(e.form) ?? null;
      }
      return { radio, name: radio ? e.name : '', owner, checked: radio && e.checked, enabled: !e.matches(':disabled') && e.tabIndex >= 0 && e.getClientRects().length > 0 };
    });
  });
  return planStops(controls);
}

/** The index (into the plan's control list) of the element that holds focus now; -1: none of them. */
export async function focusedControl(page: Page): Promise<number> {
  return page.evaluate((): number => (window as unknown as { __controls: Element[] }).__controls.indexOf(document.activeElement as Element));
}

/**
 * For the radio that holds keyboard focus now (reached by Tab, or by an arrow key, which also selected it): the style of every element in the SAME state with the focus taken off,
 * kept in the page for the next `focusStop`. The state is produced the way a user produces it, not set from code: the selection is whatever the real key press made (the component
 * has handled its change event), the focus is removed with `blur()`, two frames pass (the component's re-render and any style change have settled), and the style is read; then
 * the focus is put back on the same radio. A script focus() after a key press matches `:focus-visible` (the browser's heuristic: the last input was the keyboard), which is checked,
 * so the measured state afterwards is "this radio selected AND focused by keyboard". Returns a problem text when the radio did not get its keyboard focus back, else null.
 */
export async function selectedBase(page: Page): Promise<string | null> {
  return page.evaluate(async (): Promise<string | null> => {
    const el = document.activeElement;
    if (!(el instanceof HTMLInputElement) || el.type !== 'radio') return null;
    const root = document.querySelector('main') ?? document.body;
    const w = window as unknown as { __selBase?: { el: Element; map: Map<Element, string> } };
    const sig = (e: Element): string => {
      const c = getComputedStyle(e);
      return [c.outlineStyle, c.outlineWidth, c.outlineColor, c.outlineOffset, c.boxShadow].join('|');
    };
    const frames = (): Promise<void> => new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(() => done())));
    // Transitions off, so that the style read is the final one on both sides; nothing is set that a user would not set.
    const quiet = document.createElement('style');
    quiet.textContent = '*, *::before, *::after { transition: none !important; animation: none !important; }';
    document.head.append(quiet);
    try {
      el.blur();
      await frames();
      const map = new Map<Element, string>();
      for (const e of [root, ...root.querySelectorAll('*')]) map.set(e, sig(e));
      w.__selBase = { el, map };
      el.focus();
      await frames();
    } finally {
      quiet.remove();
    }
    if (document.activeElement !== el) return 'the radio did not take its focus back after the base was read';
    if (!el.matches(':focus-visible')) return 'the radio took its focus back without keyboard focus visibility (:focus-visible does not match): the focused state cannot be measured';
    return null;
  });
}

/** The focus indicators of the element that holds focus now: every element of its control (its label, or its parent) whose outline or box shadow differs from before focus. */
export async function focusStop(page: Page): Promise<FocusStop | null> {
  return page.evaluate((): FocusStop | null => {
    const root = document.querySelector('main') ?? document.body;
    const active = document.activeElement;
    if (active === null || active === document.body) return null;
    const w = window as unknown as { __ringBase: Map<Element, string>; __selBase?: { el: Element; map: Map<Element, string> } };
    // A radio is compared with the page in the SAME selection state without keyboard focus (`selectedBase`, taken a moment ago, once): whatever follows the selection (a `:checked`
    // rule, a class the component sets on change) is in both, so only the difference focus makes is judged. Anything else: the page before any focus.
    const sel = w.__selBase;
    delete w.__selBase;
    const base = active instanceof HTMLInputElement && active.type === 'radio' && sel !== undefined && sel.el === active ? sel.map : w.__ringBase;
    const canvas = document.createElement('canvas');
    canvas.width = 1;
    canvas.height = 1;
    const ctx = canvas.getContext('2d', { willReadFrequently: true });
    if (ctx === null) throw new Error('no 2d canvas to read colours with');
    const toRgba = (css: string): Rgba => {
      ctx.clearRect(0, 0, 1, 1);
      // The platform's own test of a colour value, not a sentinel colour (any sentinel is also somebody's legitimate colour).
      if (!CSS.supports('color', css)) throw new Error(`the browser does not understand the colour ${JSON.stringify(css)}`);
      ctx.fillStyle = '#000000';
      ctx.fillStyle = css;
      ctx.fillRect(0, 0, 1, 1);
      const d = ctx.getImageData(0, 0, 1, 1).data;
      return { r: d[0] ?? 0, g: d[1] ?? 0, b: d[2] ?? 0, a: (d[3] ?? 0) / 255 };
    };
    // Split a comma list at its top level only (a colour function has commas inside its parentheses, at any depth).
    const splitTop = (list: string): string[] => {
      const parts: string[] = [];
      let depth = 0;
      let from = 0;
      for (let i = 0; i < list.length; i++) {
        const ch = list[i];
        if (ch === '(') depth++;
        else if (ch === ')') depth--;
        else if (ch === ',' && depth === 0) {
          parts.push(list.slice(from, i));
          from = i + 1;
        }
      }
      parts.push(list.slice(from));
      return parts;
    };
    const probe = document.createElement('div');
    probe.style.backgroundColor = 'Canvas';
    document.body.append(probe);
    const canvasColour = toRgba(getComputedStyle(probe).backgroundColor);
    probe.remove();
    const mix = (t: Rgba, u: Rgba): Rgba => ({ r: Math.round(t.r * t.a + u.r * (1 - t.a)), g: Math.round(t.g * t.a + u.g * (1 - t.a)), b: Math.round(t.b * t.a + u.b * (1 - t.a)), a: 1 });
    // The surface an indicator lies on: the backgrounds of the ancestors of the element that draws it, painted over the page's canvas.
    const surface = (from: Element | null): Rgba => {
      const layers: Rgba[] = [];
      let opaque: Rgba | null = null;
      for (let e = from; e !== null; e = e.parentElement) {
        const c = toRgba(getComputedStyle(e).backgroundColor);
        if (c.a <= 0) continue;
        if (c.a >= 1) {
          opaque = c;
          break;
        }
        layers.push(c);
      }
      let acc = opaque ?? canvasColour;
      for (const l of layers.reverse()) acc = mix(l, acc);
      return acc;
    };
    const sig = (e: Element): string => {
      const c = getComputedStyle(e);
      return [c.outlineStyle, c.outlineWidth, c.outlineColor, c.outlineOffset, c.boxShadow].join('|');
    };
    const name = (e: Element): string => {
      const t = e.tagName.toLowerCase();
      const type = e.getAttribute('type');
      const role = e.getAttribute('role');
      return `${t}${type === null ? '' : `[type=${type}]`}${role === null ? '' : `[role=${role}]`}`;
    };
    const scope = active.closest('label') ?? active.parentElement ?? active;
    const cands = new Set<Element>([active, scope, ...scope.querySelectorAll('*')]);
    const rings: Ring[] = [];
    for (const c of cands) {
      const cs = getComputedStyle(c);
      const rect = c.getBoundingClientRect();
      let opacity = 1;
      for (let e: Element | null = c; e !== null; e = e.parentElement) opacity *= Number(getComputedStyle(e).opacity);
      const visible = cs.visibility === 'visible' && opacity > 0.05;
      const changed = base.get(c) !== sig(c);
      const bg = surface(c.parentElement);
      const where = `${name(c)}${c === active ? ' (focused)' : ''}`;
      const ow = parseFloat(cs.outlineWidth);
      if (cs.outlineStyle !== 'none' && cs.outlineStyle !== 'hidden' && ow > 0) {
        const grow = ow + parseFloat(cs.outlineOffset);
        const area = Math.max(0, rect.width + 2 * grow) * Math.max(0, rect.height + 2 * grow);
        rings.push({ kind: 'outline', where, width: ow, area: rect.width > 0 && rect.height > 0 ? area : 0, visible, changed, fg: toRgba(cs.outlineColor), bg });
      }
      if (cs.boxShadow !== 'none') {
        for (const part of splitTop(cs.boxShadow)) {
          if (/(^|\s)inset(\s|$)/.test(part)) continue;
          // The computed value is `<colour> <x> <y> <blur> <spread>` (or the lengths first): the lengths are px, whatever is left is the colour in ANY syntax the
          // browser accepts, and the browser (the canvas in toRgba), not a parser here, turns it into red, green, blue and alpha.
          const nums = (part.match(/-?[\d.]+px/g) ?? []).map(parseFloat);
          const colour = part.replace(/-?[\d.]+px/g, ' ').trim();
          if (colour === '') continue;
          const blur = nums[2] ?? 0;
          const spread = nums[3] ?? 0;
          const width = spread > 0 ? spread : blur > 0 ? blur / 2 : 0;
          if (width <= 0) continue;
          rings.push({ kind: 'shadow', where, width, area: rect.width > 0 && rect.height > 0 ? (rect.width + 2 * width) * (rect.height + 2 * width) : 0, visible, changed, fg: toRgba(colour), bg });
        }
      }
    }
    return { desc: name(active), inRow: root.contains(active), rings };
  });
}

export interface RingVerdict {
  readonly problems: string[];
  /** The best indicator found, for the report. */
  readonly best: string;
}

const fmt = (c: Rgba): string => `rgba(${c.r},${c.g},${c.b},${Math.round(c.a * 100) / 100})`;

/** WCAG 2.4.7 + 1.4.11: a visible indicator that appears on focus, with area, whose colour has contrast >= 3:1 against the surface it lies on. */
export function judgeRing(stop: FocusStop | null, minContrast = 3): RingVerdict {
  if (stop === null) return { problems: ['keyboard focus did not land on any element'], best: '' };
  if (!stop.inRow) return { problems: [`${stop.desc}: focus left the row`], best: '' };
  const real = stop.rings.filter((r) => r.changed && r.visible && r.width > 0 && r.area > 0);
  if (real.length === 0) {
    const seen = stop.rings.map((r) => `${r.where} ${r.kind} ${r.width}px${r.changed ? '' : ' (unchanged by focus)'}${r.visible ? '' : ' (invisible)'}`);
    return { problems: [`${stop.desc}: no visible focus indicator appears (outline or box-shadow with width > 0 and area, changed by focus); candidates: ${seen.join('; ') || 'none'}`], best: '' };
  }
  const scored = real.map((r) => ({ r, c: contrast(r.fg, r.bg) })).sort((a, b) => b.c - a.c);
  const top = scored[0];
  if (top === undefined) return { problems: [], best: '' };
  const best = `${top.r.where} ${top.r.kind} ${top.r.width}px ${fmt(top.r.fg)} on ${fmt(top.r.bg)} = ${top.c.toFixed(2)}:1`;
  return top.c >= minContrast ? { problems: [], best } : { problems: [`${stop.desc}: focus indicator contrast ${top.c.toFixed(2)}:1 < ${minContrast}:1 (${best})`], best };
}

// ---- containment (every visible box lies inside the box that holds it, on both axes)

export interface Held {
  readonly child: string;
  readonly parent: string;
  readonly box: Box;
  readonly within: Box;
  /** The holder clips this axis (its overflow is not visible there): what lies beyond is not painted, so it is not judged. */
  readonly clipX: boolean;
  readonly clipY: boolean;
}

/**
 * For every VISIBLE element of the row (rendered, not visibility hidden, not transparent itself or through an ancestor, not inside a graphic): its border box and the border box
 * of the element that holds it, the nearest ancestor that is a box of its own (not `display: contents`, not an inline box, whose rectangle is a font's content area and not a
 * container). The focus ring and a shadow are not part of a border box, so a decoration drawn that way is never reported. An element that is not drawn (a native control laid
 * transparent over a drawn track) is skipped by what is measured (opacity, visibility, size), not by name. Absolutely positioned elements are held by the box they are placed
 * against (their offset parent), and a fixed one by none. Animations and transitions are switched off while the probe measures: a turning spinner's bounding rectangle
 * changes with its angle, and the layout is judged at rest.
 */
export async function held(page: Page): Promise<Held[]> {
  await page.evaluate(() => document.fonts.ready.then(() => undefined));
  return page.evaluate((): Held[] => {
    const main = document.querySelector('main') ?? document.body;
    const describe = (el: Element): string => {
      const id = el.id === '' ? '' : `#${el.id}`;
      const cls = typeof el.className === 'string' && el.className !== '' ? `.${el.className.trim().split(/\s+/).join('.')}` : '';
      return `${el.tagName.toLowerCase()}${id}${cls}`;
    };
    const box = (r: DOMRect): Box => ({ left: r.left, right: r.right, top: r.top, bottom: r.bottom });
    const drawn = (e: Element): boolean => {
      const r = e.getBoundingClientRect();
      if (e.getClientRects().length === 0 || r.width <= 0 || r.height <= 0) return false;
      const st = getComputedStyle(e);
      if (st.display === 'none' || st.display === 'contents' || st.visibility !== 'visible') return false;
      for (let a: Element | null = e; a !== null; a = a.parentElement) if (Number(getComputedStyle(a).opacity) <= 0) return false;
      return true;
    };
    const holder = (e: Element): Element | null => {
      const st = getComputedStyle(e);
      if (st.position === 'fixed') return null;
      if (st.position === 'absolute') {
        const op = (e as HTMLElement).offsetParent;
        return op !== null && main.contains(op) ? op : null;
      }
      for (let p = e.parentElement; p !== null && main.contains(p); p = p.parentElement) {
        const d = getComputedStyle(p).display;
        if (d !== 'contents' && d !== 'inline') return p;
      }
      return null;
    };
    // An animation moves a box (a spinner's bounding rectangle grows and shrinks as it turns): the layout is judged at rest, with animations and transitions off while this probe runs.
    const rest = document.createElement('style');
    rest.textContent = '*, *::before, *::after { animation: none !important; transition: none !important; }';
    document.head.append(rest);
    const out: Held[] = [];
    for (const el of Array.from(main.querySelectorAll('*'))) {
      if (el.closest('svg') !== null && el.tagName.toLowerCase() !== 'svg') continue;
      if (!drawn(el)) continue;
      const h = holder(el);
      if (h === null) continue;
      const hs = getComputedStyle(h);
      out.push({ child: describe(el), parent: describe(h), box: box(el.getBoundingClientRect()), within: box(h.getBoundingClientRect()), clipX: hs.overflowX !== 'visible', clipY: hs.overflowY !== 'visible' });
    }
    rest.remove();
    return out;
  });
}

/** A box may lie this far outside its holder (sub-pixel rounding). */
export const CONTAIN_TOLERANCE = 1;

export function judgeContainment(items: readonly Held[], tolerance = CONTAIN_TOLERANCE): string[] {
  const out: string[] = [];
  const axes = (h: Held): string[] => {
    const a: string[] = [];
    if (!h.clipX && (h.box.left < h.within.left - tolerance || h.box.right > h.within.right + tolerance)) a.push(`inline axis: ${h.box.left.toFixed(1)}..${h.box.right.toFixed(1)} against ${h.within.left.toFixed(1)}..${h.within.right.toFixed(1)}`);
    if (!h.clipY && (h.box.top < h.within.top - tolerance || h.box.bottom > h.within.bottom + tolerance)) a.push(`block axis: ${h.box.top.toFixed(1)}..${h.box.bottom.toFixed(1)} against ${h.within.top.toFixed(1)}..${h.within.bottom.toFixed(1)}`);
    return a;
  };
  for (const h of items) for (const a of axes(h)) out.push(`containment: ${h.child} lies outside ${h.parent} on the ${a}`);
  return out;
}

// ---- target size (WCAG 2.5.8)

/**
 * What the page says about a control that the INLINE exception of WCAG 2.2 SC 2.5.8 Target Size (Minimum) depends on. The exception reads: "Inline: The target is in a
 * sentence or its size is otherwise constrained by the line-height of non-target text" (Understanding SC 2.5.8, "Inline"). The rule here takes ONLY that case, and every
 * condition is measured in the rendered page (no class name, no component list, no per-row opt-out):
 *  1. `anchor`: the control is an `a` with an `href` (a button, an input, an element with a button role is never inline text);
 *  2. `display`: its own computed display is `inline` (an inline-block, inline-flex or block link is sized by itself: its size is not constrained by a line, so it is not exempt);
 *  3. `sentence`: its nearest block-level ancestor holds, outside the link and outside every other control, at least one DRAWN non-blank text node (not the visually hidden idiom,
 *     which is a 1 px box): a link alone in its block, or among other links and icons only, is a list of links and not a sentence;
 *  4. `drawsText`: the link draws words itself (an icon-only link is not "in a sentence" in any useful sense).
 * `lineHeight` is the tallest line box of the link, judged against INLINE_FLOOR so a collapsed link is not exempt by being inline.
 */
export interface InlineFacts {
  readonly anchor: boolean;
  readonly display: string;
  readonly sentence: boolean;
  readonly drawsText: boolean;
  readonly lineHeight: number;
}

export interface Target {
  readonly desc: string;
  readonly receiver: string;
  readonly width: number;
  readonly height: number;
  readonly inline?: InlineFacts;
}

/**
 * The floor of an exempt inline link: the tallest line box of its words, in CSS px. 12 is half of the 24 px minimum: an inline box is as tall as the font's content area
 * (about 1.15 em), so a link whose words are shorter than 12 px is a collapsed link or text too small to read, and is judged, not exempted. A fixed number rather than a
 * multiple of the font size: a multiple would let a link whose font size was shrunk to nothing meet its own floor.
 */
export const INLINE_FLOOR = 12;

/** For every enabled control: the element that RECEIVES a click at the control's centre (its label when it sits inside one) and that element's rendered size, plus the facts of InlineFacts. */
export async function clickTargets(page: Page): Promise<Target[]> {
  return page.evaluate((): Target[] => {
    const root = document.querySelector('main') ?? document.body;
    const name = (e: Element): string => {
      const type = e.getAttribute('type');
      const role = e.getAttribute('role');
      return `${e.tagName.toLowerCase()}${type === null ? '' : `[type=${type}]`}${role === null ? '' : `[role=${role}]`}`;
    };
    // "Drawn" is the notion of the forced-colours probe below (rendered: a box, visible, not transparent; and a box larger than 1 x 1 px, which leaves out the visually hidden idiom).
    const rendered = (e: Element): boolean => {
      const r = e.getBoundingClientRect();
      if (e.getClientRects().length === 0 || r.width <= 0 || r.height <= 0) return false;
      if (getComputedStyle(e).visibility !== 'visible') return false;
      for (let a: Element | null = e; a !== null; a = a.parentElement) if (Number(getComputedStyle(a).opacity) <= 0) return false;
      return true;
    };
    const drawnText = (t: Node): boolean => {
      const holder = t.parentElement;
      if ((t.textContent ?? '').trim() === '' || holder === null || !rendered(holder)) return false;
      const r = holder.getBoundingClientRect();
      return r.width > 1 && r.height > 1;
    };
    const controls = 'a[href], button, input, select, textarea, label, [role="button"]';
    const facts = (el: HTMLElement): InlineFacts => {
      const display = getComputedStyle(el).display;
      let drawsText = false;
      for (const w = document.createTreeWalker(el, NodeFilter.SHOW_TEXT); !drawsText && w.nextNode() !== null; ) drawsText = drawnText(w.currentNode);
      let block: Element = el;
      for (let p = el.parentElement; p !== null; p = p.parentElement) {
        block = p;
        const d = getComputedStyle(p).display;
        if (d !== 'inline' && d !== 'contents') break;
      }
      let sentence = false;
      for (const w = document.createTreeWalker(block, NodeFilter.SHOW_TEXT); !sentence && w.nextNode() !== null; ) {
        const t = w.currentNode;
        sentence = t.parentElement !== null && t.parentElement.closest(controls) === null && drawnText(t);
      }
      const lines = [...el.getClientRects()];
      return { anchor: el instanceof HTMLAnchorElement && el.hasAttribute('href'), display, sentence, drawsText, lineHeight: lines.length === 0 ? 0 : Math.max(...lines.map((l) => l.height)) };
    };
    return [...root.querySelectorAll<HTMLElement>('button, a[href], input:not([type="hidden"]), select, textarea')]
      .filter((e) => !e.matches(':disabled'))
      .map((el) => {
        el.scrollIntoView({ block: 'center', inline: 'center' });
        const inline = facts(el);
        // A link that flows in a line is measured as the box it is: the centre of a link that wraps can lie on the text of the line, and the element that receives the click there is not it.
        const own = inline.anchor && inline.display === 'inline';
        const r = el.getBoundingClientRect();
        const hit = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
        const recv = own || hit === null ? el : (hit.closest('label') ?? hit.closest('button, a[href], input, select, textarea') ?? hit);
        const rr = recv.getBoundingClientRect();
        return { desc: name(el), receiver: name(recv), width: rr.width, height: rr.height, inline };
      });
  });
}

/** Why a control is not an inline target (the maintainer's next step), or null when it is one. Facts absent: nothing measured, nothing to say. */
export function notInline(f: InlineFacts | undefined): string | null {
  if (f === undefined) return null;
  if (!f.anchor) return 'only a link with an href is exempt as an inline target';
  if (f.display !== 'inline') return `an inline link is exempt only when its display is inline; this one is ${f.display}, sized by itself`;
  if (!f.drawsText) return 'an inline link is exempt only when it draws text; this one has no text';
  if (!f.sentence) return 'an inline link is exempt only inside a sentence; this one is alone in its block';
  return null;
}

export function judgeTargets(targets: readonly Target[], min = 24): string[] {
  if (targets.length === 0) return []; // every control of the row is disabled: an inactive target is exempt from the size rule
  const out: string[] = [];
  for (const t of targets) {
    const why = notInline(t.inline);
    if (t.inline !== undefined && why === null) {
      // WCAG 2.2 SC 2.5.8, exception "Inline": exempt from min x min, still judged on a floor that catches a collapsed link.
      if (t.inline.lineHeight < INLINE_FLOOR - 0.01) out.push(`${t.desc}: an inline link in a sentence is exempt from ${min} x ${min}, but its line box is ${t.inline.lineHeight.toFixed(2)} CSS px tall, below the ${INLINE_FLOOR} px floor: a collapsed link`);
      continue;
    }
    if (t.width < min - 0.01 || t.height < min - 0.01) out.push(`${t.desc}: the click target (${t.receiver}) is ${t.width.toFixed(2)} x ${t.height.toFixed(2)} CSS px, below ${min} x ${min}${why === null ? '' : `: ${why}`}`);
  }
  return out;
}

// ---- direction

export interface Geometry {
  readonly kind: 'switch' | 'checkable' | 'field';
  readonly checked: boolean;
  readonly input: Box;
  readonly track: Box | null;
  readonly thumb: Box | null;
  readonly labelText: Box | null;
}

/** The first control of the row, its visual track and thumb (a switch: the next sibling and its first child), and the union of the text boxes of its label. */
export async function geometry(page: Page): Promise<Geometry | null> {
  return page.evaluate((): Geometry | null => {
    const root = document.querySelector('main') ?? document.body;
    const input = root.querySelector<HTMLInputElement>('input:not([type="hidden"])');
    if (input === null) return null;
    const box = (r: DOMRect): Box => ({ left: r.left, right: r.right, top: r.top, bottom: r.bottom });
    const isSwitch = input.getAttribute('role') === 'switch';
    const sib = input.nextElementSibling;
    const track = isSwitch && sib !== null ? sib : null;
    const thumb = track?.firstElementChild ?? null;
    const label = input.labels?.[0] ?? null;
    let text: Box | null = null;
    if (label !== null) {
      const walker = document.createTreeWalker(label, NodeFilter.SHOW_TEXT);
      for (let n = walker.nextNode(); n !== null; n = walker.nextNode()) {
        if ((n.textContent ?? '').trim() === '') continue;
        const range = document.createRange();
        range.selectNodeContents(n);
        const b = box(range.getBoundingClientRect());
        text = text === null ? b : { left: Math.min(text.left, b.left), right: Math.max(text.right, b.right), top: Math.min(text.top, b.top), bottom: Math.max(text.bottom, b.bottom) };
      }
    }
    const kind = isSwitch ? 'switch' : input.type === 'checkbox' || input.type === 'radio' ? 'checkable' : 'field';
    return { kind, checked: input.checked, input: box(input.getBoundingClientRect()), track: track === null ? null : box(track.getBoundingClientRect()), thumb: thumb === null ? null : box(thumb.getBoundingClientRect()), labelText: text };
  });
}

const cx = (b: Box): number => (b.left + b.right) / 2;
/** The share of `a`'s width that lies inside `b`'s horizontal extent (the native control is as tall as the label, the track is not: only the inline axis says which side it is on). */
const overlap = (a: Box, b: Box): number => {
  const w = Math.max(0, Math.min(a.right, b.right) - Math.max(a.left, b.left));
  return a.right > a.left ? w / (a.right - a.left) : 0;
};

/** The same row measured under `dir=ltr` and `dir=rtl`: what must mirror. Rectangles only. */
export function judgeDirection(ltr: Geometry, rtl: Geometry): string[] {
  const out: string[] = [];
  for (const [dir, g] of [['ltr', ltr], ['rtl', rtl]] as const) {
    const sign = dir === 'ltr' ? 1 : -1;
    if (g.kind === 'switch' && g.track !== null) {
      if (overlap(g.input, g.track) < 0.9) out.push(`${dir}: the switch's native control does not lie over its track (overlap ${(overlap(g.input, g.track) * 100).toFixed(0)}%; input ${g.input.left.toFixed(1)}..${g.input.right.toFixed(1)}, track ${g.track.left.toFixed(1)}..${g.track.right.toFixed(1)})`);
      if (g.thumb !== null) {
        const dx = cx(g.thumb) - cx(g.track);
        const want = (g.checked ? 1 : -1) * sign;
        if (Math.abs(dx) < 1 || Math.sign(dx) !== want) out.push(`${dir}: the ${g.checked ? 'checked' : 'unchecked'} thumb sits ${dx.toFixed(1)} px from the track centre, expected toward the ${want > 0 ? 'right' : 'left'} edge`);
        if (g.thumb.left < g.track.left - 1 || g.thumb.right > g.track.right + 1) out.push(`${dir}: the thumb leaves its track`);
      }
    }
    if (g.labelText !== null) {
      const box = g.track ?? g.input;
      if (g.kind === 'field') {
        const d = cx(g.labelText) - cx(g.input);
        if (Math.sign(d) !== -sign) out.push(`${dir}: the field's label centre is ${d.toFixed(1)} px from the field centre, expected the ${sign > 0 ? 'left' : 'right'} (start) side`);
      } else if (sign > 0 ? g.labelText.left < box.right - 1 : g.labelText.right > box.left + 1) {
        out.push(`${dir}: the label text (${g.labelText.left.toFixed(1)}..${g.labelText.right.toFixed(1)}) is not on the ${sign > 0 ? 'right' : 'left'} (end) side of the control (${box.left.toFixed(1)}..${box.right.toFixed(1)})`);
      }
    }
  }
  if (ltr.kind === 'switch' && ltr.thumb !== null && ltr.track !== null && rtl.thumb !== null && rtl.track !== null && ltr.checked) {
    const a = cx(ltr.thumb) - cx(ltr.track);
    const b = cx(rtl.thumb) - cx(rtl.track);
    if (Math.sign(a) === Math.sign(b)) out.push(`the checked thumb did not move to the opposite edge: ${a.toFixed(1)} px under ltr, ${b.toFixed(1)} px under rtl`);
  }
  return out;
}

// ---- forced colours

export interface Boundary {
  readonly desc: string;
  /** What keeps the control's edge visible in forced-colours mode; null: nothing does. */
  readonly boundary: string | null;
  /** Set when `boundary` is null and the control is a link whose content is text: the underline it has at rest, which draws a text link's shape. */
  readonly textLink?: Underline;
  /** With `textLink`: every text the link draws, with the elements between it and the link. Absent: no text is out of the link's flow (a hand-built fact). */
  readonly holders?: readonly TextHolder[];
}

/** The underline of a text link in forced colours, as computed: the line list (`text-decoration-line`), whether its colour is fully transparent, and the thickness as computed. */
export interface Underline {
  readonly line: string;
  readonly clear: boolean;
  /** `auto` and `from-font` (a non-zero default) or a length. */
  readonly thickness: string;
}

/** One element between a drawn text and the link that holds it, as measured: what decides whether the link's text decoration reaches the text. */
export interface FlowStep {
  readonly tag: string;
  readonly display: string;
  readonly float: string;
  readonly position: string;
}

/** A DRAWN text of a link: the elements from the element that holds it up to, but not including, the link itself (empty: the link holds the text directly). */
export interface TextHolder {
  readonly path: readonly FlowStep[];
}

const ATOMIC_INLINE = new Set(['inline-block', 'inline-flex', 'inline-grid', 'inline-table']);

/**
 * Why a text decoration set on an ancestor does NOT reach the text under `path` (the elements from the text's holder up to just below the decorating element), or null when it
 * does. CSS Text Decoration Module Level 3, section 2.1 (line decoration): a decoration is not propagated to floating or absolutely positioned descendants, nor into the contents
 * of atomic inline-level descendants (inline-block, inline-flex, inline-grid, inline-table; also inline images, which hold no text). A float and an absolutely positioned
 * element compute to a block display, so they are tested first.
 */
export function flowBreak(path: readonly FlowStep[]): string | null {
  for (const s of path) {
    if (s.position === 'absolute' || s.position === 'fixed') return `an absolutely positioned ${s.tag}`;
    if (s.float !== 'none') return `a floated ${s.tag}`;
    if (ATOMIC_INLINE.has(s.display)) return `an ${s.display} ${s.tag}`;
  }
  return null;
}

/**
 * Whether an underline on the link reaches every text the link draws. ALL drawn texts must be in the link's inline flow: when only some are, the rest carries no mark, and the
 * conservative reading is that the link is not marked as one (it then needs a border or an outline, as an icon-only link does). Null: it reaches them (or the link draws no text);
 * otherwise the message names the first holder that broke the propagation.
 */
export function underlineReach(holders: readonly TextHolder[]): string | null {
  for (const h of holders) {
    const why = flowBreak(h.path);
    if (why !== null) return `the link's text is inside ${why}: an underline on the anchor does not reach it`;
  }
  return null;
}

/** A visible underline: the line list names `underline`, its colour is not transparent, and its thickness is not zero (`auto` and `from-font` are the font's non-zero default). */
export function underlineVisible(u: Underline): boolean {
  return /(^|\s)underline(\s|$)/.test(u.line) && !u.clear && !(parseFloat(u.thickness) === 0);
}

/**
 * In the current media emulation: for every control, whether the element(s) that carry its SHAPE draw a visible boundary. Which element that is comes from the control's
 * rendering, not from a class name: a control that has a visible box is its own shape (a checkbox or radio: its native look counts; a button, link, field, select or text area;
 * a button with the switch role), and a control with none (a switch's native input is transparent and lies over the drawn track) is drawn by the sibling that follows it, the track.
 * A boundary is a border on any side or an outline with a non-transparent colour. A TEXT LINK (an `a[href]` whose content is DRAWN text: a non-blank text node in a box larger than 1 x 1 px that meets the link's own boxes, which leaves out the visually hidden words of an icon-only link and a label placed off-screen) has no box to draw: in forced colours its
 * background is gone, so its text and its underline are its shape, and a visible underline at rest counts as its boundary like a border does (`textLink`, judged by
 * `judgeBoundaries`) ONLY when the underline reaches the text (`underlineReach`: the decoration of an anchor does not pass into an inline-block, a float or an out-of-flow descendant). A link with no text (an icon-only link) has nothing to underline and keeps the border or outline requirement. An element that is not rendered (no box, visibility hidden, opacity 0 on it or on an
 * ancestor) draws nothing, and its edge is ignored; a decoration inside the control (a switch's thumb) is not its shape and cannot stand in for it.
 */
export async function boundaries(page: Page): Promise<Boundary[]> {
  return page.evaluate((): Boundary[] => {
    const root = document.querySelector('main') ?? document.body;
    // A colour is clear when its alpha is 0 after the BROWSER has normalised it (any colour syntax), the same canvas read as the focus probe's.
    const canvas = document.createElement('canvas');
    canvas.width = 1;
    canvas.height = 1;
    const ctx = canvas.getContext('2d', { willReadFrequently: true });
    if (ctx === null) throw new Error('no 2d canvas to read colours with');
    const clear = (css: string): boolean => {
      if (!CSS.supports('color', css)) throw new Error(`the browser does not understand the colour ${JSON.stringify(css)}`);
      ctx.clearRect(0, 0, 1, 1);
      ctx.fillStyle = '#000000';
      ctx.fillStyle = css;
      ctx.fillRect(0, 0, 1, 1);
      return (ctx.getImageData(0, 0, 1, 1).data[3] ?? 0) === 0;
    };
    const name = (e: Element): string => {
      const type = e.getAttribute('type');
      const role = e.getAttribute('role');
      return `${e.tagName.toLowerCase()}${type === null ? '' : `[type=${type}]`}${role === null ? '' : `[role=${role}]`}`;
    };
    const rendered = (e: Element): boolean => {
      const r = e.getBoundingClientRect();
      if (e.getClientRects().length === 0 || r.width <= 0 || r.height <= 0) return false;
      if (getComputedStyle(e).visibility !== 'visible') return false;
      for (let a: Element | null = e; a !== null; a = a.parentElement) if (Number(getComputedStyle(a).opacity) <= 0) return false;
      return true;
    };
    const edge = (e: Element): string | null => {
      const c = getComputedStyle(e);
      for (const s of ['top', 'right', 'bottom', 'left']) {
        const style = c.getPropertyValue(`border-${s}-style`);
        if (style !== 'none' && style !== 'hidden' && parseFloat(c.getPropertyValue(`border-${s}-width`)) > 0 && !clear(c.getPropertyValue(`border-${s}-color`))) return `border ${c.getPropertyValue(`border-${s}-width`)} ${style} ${c.getPropertyValue(`border-${s}-color`)}`;
      }
      if (c.outlineStyle !== 'none' && parseFloat(c.outlineWidth) > 0 && !clear(c.outlineColor)) return `outline ${c.outlineWidth} ${c.outlineStyle}`;
      return null;
    };
    return [...root.querySelectorAll<HTMLElement>('button, a[href], input:not([type="hidden"]), select, textarea')].map((el) => {
      // What is rendered decides: the control itself when it has a visible box (a button with the switch role, a native checkbox); only when it has none (a transparent
      // native input laid over a drawn track) the sibling that follows it, which draws the track.
      const shape = !rendered(el) && el.getAttribute('role') === 'switch' && el.nextElementSibling !== null ? el.nextElementSibling : el;
      if (rendered(shape)) {
        const e = edge(shape);
        if (e !== null) return { desc: name(el), boundary: `${name(shape)}: ${e}` };
        const c = getComputedStyle(el);
        if (shape === el && el instanceof HTMLInputElement && (el.type === 'checkbox' || el.type === 'radio') && c.appearance !== 'none') return { desc: name(el), boundary: `native ${el.type} look (appearance ${c.appearance})` };
      }
      // A text link: no edge of its own, but its words are drawn and underlined. What the underline IS is reported, the verdict is judgeBoundaries'.
      // "Text" means words that are DRAWN: a non-blank text node whose holder is rendered with a box larger than 1 x 1 px (the visually hidden idiom is a 1 px box: its words
      // are part of the accessible name and draw nothing, so an icon-only link that carries them is still an icon-only link).
      // A text counts as DRAWN only when its box also meets the link's own boxes: a label placed off-screen at normal size draws nothing the link shows.
      const overlaps = (x: DOMRect, y: DOMRect): boolean => Math.min(x.right, y.right) - Math.max(x.left, y.left) > 0 && Math.min(x.bottom, y.bottom) - Math.max(x.top, y.top) > 0;
      const drawnHolders = (a: Element): TextHolder[] => {
        const out: TextHolder[] = [];
        const own = [...a.getClientRects()];
        const walker = document.createTreeWalker(a, NodeFilter.SHOW_TEXT);
        for (let t = walker.nextNode(); t !== null; t = walker.nextNode()) {
          const holder = t.parentElement;
          if ((t.textContent ?? '').trim() === '' || holder === null || !rendered(holder)) continue;
          const r = holder.getBoundingClientRect();
          if (!(r.width > 1 && r.height > 1)) continue;
          const range = document.createRange();
          range.selectNodeContents(t);
          if (![...range.getClientRects()].some((tr) => own.some((ar) => overlaps(tr, ar)))) continue;
          const path: FlowStep[] = [];
          for (let e: Element | null = holder; e !== null && e !== a; e = e.parentElement) {
            const cs = getComputedStyle(e);
            path.push({ tag: e.tagName.toLowerCase(), display: cs.display, float: cs.float, position: cs.position });
          }
          out.push({ path });
        }
        return out;
      };
      const holders = el instanceof HTMLAnchorElement && el.hasAttribute('href') && rendered(el) ? drawnHolders(el) : [];
      if (holders.length > 0) {
        const c = getComputedStyle(el);
        return { desc: name(el), boundary: null, textLink: { line: c.textDecorationLine, clear: clear(c.textDecorationColor), thickness: c.textDecorationThickness }, holders };
      }
      return { desc: name(el), boundary: null };
    });
  });
}

export function judgeBoundaries(b: readonly Boundary[]): string[] {
  const out: string[] = [];
  for (const x of b) {
    if (x.boundary !== null) continue;
    const reach = x.textLink === undefined ? null : underlineReach(x.holders ?? []);
    if (reach !== null) out.push(`${x.desc}: ${reach}; the link has no border or outline either, so nothing in forced-colours mode marks it as a link`);
    else if (x.textLink === undefined) out.push(`${x.desc}: the element that draws the control's shape has no visible non-transparent border or outline (and no native look) in forced-colours mode: the control's edge is not drawn`);
    else if (!underlineVisible(x.textLink)) out.push(`${x.desc}: a text link needs a visible underline, or a border or outline, in forced-colours mode (text-decoration-line ${x.textLink.line}, ${x.textLink.clear ? 'transparent' : 'opaque'} colour, thickness ${x.textLink.thickness}): its words are drawn but nothing marks it as a link`);
  }
  return out;
}

// ---- reduced motion

/** In the current media emulation: every element of the row that has a transition (duration > 0 on a named property) or an animation (duration > 0). */
export async function motion(page: Page): Promise<string[]> {
  return page.evaluate((): string[] => {
    const root = document.querySelector('main') ?? document.body;
    const secs = (s: string): number => parseFloat(s) * (s.trim().endsWith('ms') ? 0.001 : 1);
    const out: string[] = [];
    for (const e of [root, ...root.querySelectorAll('*')]) {
      const c = getComputedStyle(e);
      const props = c.transitionProperty.split(',').map((s) => s.trim());
      const durs = c.transitionDuration.split(',').map(secs);
      if (props.some((p) => p !== 'none') && durs.some((d) => d > 0)) out.push(`${e.tagName.toLowerCase()} transition ${c.transitionDuration} on ${c.transitionProperty}`);
      if (c.animationName !== 'none' && c.animationDuration.split(',').map(secs).some((d) => d > 0)) out.push(`${e.tagName.toLowerCase()} animation ${c.animationName} ${c.animationDuration}`);
    }
    return out;
  });
}
