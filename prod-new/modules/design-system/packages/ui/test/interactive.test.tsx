// provenance: candidate; ttl: 2027-06-30; subject: a component is interactive when any row of it renders an element a keyboard user can focus (decided from the rendered tree, not from source text), and an interactive component draws its focus ring from color.border.focus on :focus-visible and has a test that calls expectAccessibleName(
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { focusRingOk, focusRingTargets } from './css.ts';
import { structureFindings } from './rules.ts';
import { focusableWithoutRing, isRowModule, keyboardFocusable, rendersFocusable } from './support/rendered.ts';
import type { Row } from './support/rendered.ts';

const here = dirname(fileURLToPath(import.meta.url));
const srcDir = join(here, '..', 'src');
const componentsDir = join(srcDir, 'components');
const names = readdirSync(componentsDir, { withFileTypes: true }).filter((d) => d.isDirectory()).map((d) => d.name).sort();
const sheet = (name: string): string => {
  const plain = join(componentsDir, name, `${name}.css`);
  return readFileSync(existsSync(plain) ? plain : join(componentsDir, name, `${name}.module.css`), 'utf8');
};

const rowFiles = readdirSync(join(here, 'rows')).filter((f) => f.endsWith('.rows.tsx')).sort();
const modules: unknown[] = await Promise.all(rowFiles.map((f) => import(`./rows/${f.slice(0, -'.rows.tsx'.length)}.rows.tsx`)));
const ROWS: Row[] = modules.filter(isRowModule).flatMap((m) => [...m.rows]);
const rowsOf = (name: string): Row[] => ROWS.filter((r) => r.component === name);

/** Derived from the component DIRECTORIES and what their rows render: there is no list of names. */
const interactive = new Set(names.filter((name) => rendersFocusable(rowsOf(name))));
/** Where a focus ring is drawn, from EVERY stylesheet: a component may draw its ring through the component it renders (an icon button is a Button). */
const ringTargets = names.flatMap((name) => focusRingTargets(sheet(name)));

describe('the components that are interactive, decided from their rendered rows', () => {
  it('every component directory has rows to decide from (an empty list would read as "not interactive")', () => {
    expect(names.filter((name) => rowsOf(name).length === 0)).toEqual([]);
    expect(names).toContain('Button');
  });

  it('a native control is interactive, a status label, a card and a callout are not', () => {
    for (const name of ['Button', 'IconButton', 'Input', 'Checkbox', 'Switch']) expect(interactive.has(name), name).toBe(true);
    for (const name of ['Badge', 'Card', 'Callout']) expect(interactive.has(name), name).toBe(false);
  });

  for (const name of names) {
    it(`${name}: an interactive component draws its focus ring from color.border.focus on :focus-visible`, () => {
      if (!interactive.has(name)) return;
      expect(focusableWithoutRing(rowsOf(name), ringTargets), `${name}: a focusable element it renders has no :focus-visible rule that sets a visible outline from var(--ds-color-border-focus)`).toEqual([]);
    });
  }

  it('the test of every interactive component calls expectAccessibleName(', () => {
    expect(structureFindings(srcDir, interactive).filter((f) => f.rule === 'accessible-name-call').map((f) => f.text)).toEqual([]);
  });
});

describe('what counts as focusable by keyboard', () => {
  const row = (render: Row['render']): Row => ({ component: 'Probe', state: 'probe', render });

  it('a native control is; a disabled one is not, even with a tabindex', () => {
    expect(rendersFocusable([row(() => <button type="button">x</button>)])).toBe(true);
    expect(rendersFocusable([row(() => <a href="/x">x</a>)])).toBe(true);
    expect(rendersFocusable([row(() => <a>x</a>)]), 'an anchor with no href').toBe(false);
    expect(rendersFocusable([row(() => <input type="hidden" />)])).toBe(false);
    expect(rendersFocusable([row(() => <button type="button" disabled>x</button>)])).toBe(false);
    expect(rendersFocusable([row(() => <button type="button" disabled tabIndex={0}>x</button>)])).toBe(false);
  });

  it('anything with a tabindex of 0 or more is; -1 and no tabindex are not', () => {
    expect(rendersFocusable([row(() => <span tabIndex={0}>x</span>)])).toBe(true);
    expect(rendersFocusable([row(() => <span tabIndex={3}>x</span>)])).toBe(true);
    expect(rendersFocusable([row(() => <span tabIndex={-1}>x</span>)])).toBe(false);
    expect(rendersFocusable([row(() => <span>x</span>)])).toBe(false);
    expect(rendersFocusable([row(() => <button type="button" tabIndex={-1}>x</button>)]), 'a native control taken out of the tab order').toBe(false);
  });

  it('one focusable row among others is enough; an element marked data-row-content (the caller\'s own control inside a container) is not counted', () => {
    expect(rendersFocusable([row(() => <p>x</p>), row(() => <span tabIndex={0}>x</span>)])).toBe(true);
    expect(rendersFocusable([row(() => <div><button type="button" data-row-content="">x</button></div>)])).toBe(false);
    expect(rendersFocusable([row(() => <div><span data-row-content=""><button type="button">x</button></span></div>)]), 'inside the marked element').toBe(false);
    expect(rendersFocusable([row(() => <div><button type="button" data-row-content="">x</button><span tabIndex={0}>y</span></div>)])).toBe(true);
  });

  it('keyboardFocusable reads the element, not its class or its name', () => {
    const el = document.createElement('div');
    expect(keyboardFocusable(el)).toBe(false);
    el.setAttribute('tabindex', '0');
    expect(keyboardFocusable(el)).toBe(true);
    el.setAttribute('tabindex', '');
    expect(keyboardFocusable(el), 'an empty tabindex is not a number').toBe(false);
    el.setAttribute('tabindex', '1.5');
    expect(keyboardFocusable(el), 'not an integer').toBe(false);
  });

  it('a badge that took focus would be interactive and would fail the focus-ring rule: its stylesheet has no :focus-visible rule', () => {
    expect(rendersFocusable([row(() => <span className="ds-badge" tabIndex={0}>Paid</span>)])).toBe(true);
    expect(focusableWithoutRing([row(() => <span className="ds-badge" tabIndex={0}>Paid</span>)], ringTargets), 'no sheet draws a ring on it').toHaveLength(1);
    expect(focusRingOk(sheet('Badge'))).toBe(false);
  });

  it('a ring target is the compound that takes focus, with the pseudo-class off, also when the ring is drawn on a sibling', () => {
    expect(focusRingTargets('.a:focus-visible { outline: var(--ds-border-width-medium) solid var(--ds-color-border-focus); }')).toEqual(['.a']);
    expect(focusRingTargets('.a:focus-visible + .b, .c:focus-visible { outline: var(--ds-border-width-medium) solid var(--ds-color-border-focus); }')).toEqual(['.a', '.c']);
    expect(focusRingTargets('.a:focus-visible { outline: none; }'), 'a removal is not a ring').toEqual([]);
    expect(focusRingTargets('.a:focus { outline: var(--ds-border-width-medium) solid var(--ds-color-border-focus); }'), ':focus is not :focus-visible').toEqual([]);
    expect(focusableWithoutRing([row(() => <button type="button" className="other">x</button>)], ['.a'])).toHaveLength(1);
    expect(focusableWithoutRing([row(() => <button type="button" className="a">x</button>)], ['.a'])).toEqual([]);
  });

  it('an icon button is interactive (a native button inside), so the focus-ring and accessible-name rules apply to it, and Button\'s ring covers it', () => {
    expect(rendersFocusable(rowsOf('IconButton'))).toBe(true);
    expect(focusableWithoutRing(rowsOf('IconButton'), ringTargets)).toEqual([]);
    expect(rendersFocusable(rowsOf('Badge'))).toBe(false);
    expect(readFileSync(join(componentsDir, 'IconButton', 'IconButton.test.tsx'), 'utf8')).toContain('expectAccessibleName(');
  });
});
