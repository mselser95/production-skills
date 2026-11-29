// provenance: candidate; ttl: 2027-06-30; subject: a component is interactive when any row of it renders an element a keyboard user can focus (decided from the rendered tree, not from source text), and an interactive component draws its focus ring from color.border.focus on :focus-visible and has a test that calls expectAccessibleName(
import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import type { ReactNode } from 'react';
import { describe, expect, it } from 'vitest';
import { classPrefixOf, focusRingOk, focusRingTargets, foreignFocusRings, ownFocusRingTargets, RING_SOURCES, universalFocusRings } from './css.ts';
import { structureFindings } from './rules.ts';
import { CONTAINER_COMPONENTS, focusableWithoutRing, isControl, isRowModule, keyboardFocusable, noEnabledRow, rendersInteractive, rowMarkerFindings } from './support/rendered.ts';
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
const interactive = new Set(names.filter((name) => rendersInteractive(rowsOf(name))));
/** The class prefixes whose ring targets count for a component: its own stylesheet's, and the one it documents as its source (an icon button is a Button, `RING_SOURCES`). */
const prefixesOf = (name: string): string[] => [name, ...(RING_SOURCES[name] ?? [])].map(classPrefixOf);
/** Where a focus ring is drawn for a component: the targets of its own stylesheet and of its documented source, each naming a class of the sheet it is in. */
const ringTargetsFor = (name: string): string[] => [name, ...(RING_SOURCES[name] ?? [])].flatMap((from) => ownFocusRingTargets(sheet(from), [classPrefixOf(from)]));
const ringTargets = names.flatMap((name) => ringTargetsFor(name));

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
      expect(focusableWithoutRing(rowsOf(name), ringTargetsFor(name)), `${name}: a focusable element it renders has no :focus-visible rule that sets a visible outline from var(--ds-color-border-focus)`).toEqual([]);
    });
  }

  for (const name of names) {
    it(`${name}: the rows file has an enabled row when it renders controls, and marks no row content outside a container`, () => {
      expect(noEnabledRow(rowsOf(name)), name).toEqual([]);
      expect(rowMarkerFindings(rowsOf(name)), name).toEqual([]);
      expect(universalFocusRings(sheet(name)), `${name}.css: a focus ring on every element`).toEqual([]);
      expect(foreignFocusRings(sheet(name), prefixesOf(name)), `${name}.css: a focus ring on a selector that can match another component's elements`).toEqual([]);
    });
  }

  it('the container components, the only ones whose rows may mark the caller\'s own content, are exactly these (a new one is a visible edit)', () => {
    expect([...CONTAINER_COMPONENTS]).toEqual(['Card']);
  });

  it('the test of every interactive component calls expectAccessibleName(', () => {
    expect(structureFindings(srcDir, interactive).filter((f) => f.rule === 'accessible-name-call').map((f) => f.text)).toEqual([]);
  });
});

describe('what counts as focusable by keyboard', () => {
  const row = (render: Row['render']): Row => ({ component: 'Probe', state: 'probe', render });

  it('a native control is, disabled or not (a disabled button is still a button); an anchor with no href and a hidden input are not', () => {
    expect(rendersInteractive([row(() => <button type="button">x</button>)])).toBe(true);
    expect(rendersInteractive([row(() => <a href="/x">x</a>)])).toBe(true);
    expect(rendersInteractive([row(() => <a>x</a>)]), 'an anchor with no href').toBe(false);
    expect(rendersInteractive([row(() => <input type="hidden" />)])).toBe(false);
    expect(rendersInteractive([row(() => <button type="button" disabled>x</button>)]), 'disabled').toBe(true);
    expect(rendersInteractive([row(() => <button type="button" disabled tabIndex={0}>x</button>)])).toBe(true);
  });

  it('anything with a tabindex of 0 or more is; -1 and no tabindex are not; an editable region is', () => {
    expect(rendersInteractive([row(() => <span tabIndex={0}>x</span>)])).toBe(true);
    expect(rendersInteractive([row(() => <span tabIndex={3}>x</span>)])).toBe(true);
    expect(rendersInteractive([row(() => <span tabIndex={-1}>x</span>)])).toBe(false);
    expect(rendersInteractive([row(() => <span>x</span>)])).toBe(false);
    expect(rendersInteractive([row(() => <button type="button" tabIndex={-1}>x</button>)]), 'a native control taken out of the tab order').toBe(false);
    expect(rendersInteractive([row(() => <div contentEditable suppressContentEditableWarning>x</div>)]), 'contenteditable').toBe(true);
    expect(rendersInteractive([row(() => <div contentEditable="plaintext-only" suppressContentEditableWarning>x</div>)]), 'plaintext-only').toBe(true);
    expect(rendersInteractive([row(() => <div contentEditable={false}>x</div>)]), 'contenteditable=false').toBe(false);
  });

  it('a rows file with ONLY disabled rows is still interactive, and is a finding of its own: no enabled row', () => {
    const only = [row(() => <button type="button" disabled>Go</button>)];
    expect(rendersInteractive(only)).toBe(true);
    expect(noEnabledRow(only)).toHaveLength(1);
    expect(noEnabledRow(only)[0]).toContain('no enabled row');
    expect(noEnabledRow([...only, row(() => <button type="button">Go</button>)]), 'the default row is there').toEqual([]);
    expect(noEnabledRow([row(() => <p>x</p>)]), 'not interactive: nothing to find').toEqual([]);
    expect(noEnabledRow([row(() => <button type="button" aria-disabled="true" aria-busy="true">Go</button>)]), 'a loading button stays focusable').toEqual([]);
  });

  it('a Ghost (a native button, no focus ring, no name assertion) with only a disabled row does not escape: it is interactive, has no ring and has no enabled row', () => {
    const ghost = (props: Record<string, unknown>): Row => ({ component: 'Ghost', state: 'ghost', render: () => <button type="button" className="ds-ghost" {...props}>Go</button> });
    expect(rendersInteractive([ghost({ disabled: true })])).toBe(true);
    expect(focusableWithoutRing([ghost({})], ringTargets), 'with an enabled row the ring rule names it').toHaveLength(1);
    expect(noEnabledRow([ghost({ disabled: true })])).toHaveLength(1);
  });

  it('one control row among others is enough; an element marked data-row-content in a CONTAINER row (the caller\'s own control inside it) is not counted', () => {
    const card = (render: Row['render']): Row => ({ component: 'Card', state: 'card', render });
    expect(rendersInteractive([row(() => <p>x</p>), row(() => <span tabIndex={0}>x</span>)])).toBe(true);
    expect(rendersInteractive([card(() => <div><button type="button" data-row-content="">x</button></div>)])).toBe(false);
    expect(rendersInteractive([card(() => <div><span data-row-content=""><button type="button">x</button></span></div>)]), 'inside the marked element').toBe(false);
    expect(rendersInteractive([card(() => <div><button type="button" data-row-content="">x</button><span tabIndex={0}>y</span></div>)])).toBe(true);
    expect(rendersInteractive([row(() => <div><button type="button" data-row-content="">x</button></div>)]), 'a row of a component that is not a container: the marker is ignored').toBe(true);
  });

  it('the marker is refused where it could hide a component\'s own control: a prop on a component, a non-container row, a component inside a marked element', () => {
    const Ghost = (props: Record<string, unknown>) => <button type="button" {...props}>Go</button>;
    const Card = ({ children }: { children?: ReactNode }) => <article>{children}</article>;
    const at = (component: string, render: Row['render']): Row => ({ component, state: 'probe', render });
    expect(rowMarkerFindings([at('Ghost', () => <Ghost data-row-content="" />)]).join('\n'), 'on a component as a prop').toContain('passed as a prop to <Ghost>');
    expect(rowMarkerFindings([at('Ghost', () => <div><button type="button" data-row-content="">x</button></div>)]).join('\n'), 'a non-container row').toContain('not a container component');
    expect(rowMarkerFindings([at('Ghost', () => <div><button type="button" data-row-content="">x</button></div>)]).join('\n'), 'the message names the file where a container is added').toContain('CONTAINER_COMPONENTS in test/support/rendered.ts');
    expect(rowMarkerFindings([at('Card', () => <Card><button type="button" data-row-content="">x</button></Card>)]), 'the sanctioned use').toEqual([]);
    expect(rowMarkerFindings([at('Card', () => <Card><div data-row-content=""><Ghost /></div></Card>)]).join('\n'), 'a component inside the marked element').toContain('inside a data-row-content element');
    expect(rowMarkerFindings([at('Card', () => <Card><Ghost data-row-content="" /></Card>)]).join('\n'), 'a component as the child').toContain('passed as a prop to <Ghost>');
    expect(rowMarkerFindings([at('Card', () => <div><button type="button" data-row-content="">x</button></div>)]).join('\n'), 'outside the component\'s children').toContain('not inside Card');
    expect(rowMarkerFindings([at('Card', () => <Card><p>x</p></Card>)]), 'no marker, nothing to find').toEqual([]);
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
    const editable = document.createElement('div');
    editable.setAttribute('contenteditable', 'true');
    expect(keyboardFocusable(editable), 'contenteditable takes the caret').toBe(true);
    editable.setAttribute('contenteditable', 'false');
    expect(keyboardFocusable(editable)).toBe(false);
    const off = document.createElement('button');
    off.disabled = true;
    expect(isControl(off), 'a disabled control is a control').toBe(true);
    expect(keyboardFocusable(off), 'but not in the tab order').toBe(false);
  });

  it('a badge that took focus would be interactive and would fail the focus-ring rule: its stylesheet has no :focus-visible rule', () => {
    expect(rendersInteractive([row(() => <span className="ds-badge" tabIndex={0}>Paid</span>)])).toBe(true);
    expect(focusableWithoutRing([row(() => <span className="ds-badge" tabIndex={0}>Paid</span>)], ringTargets), 'no sheet draws a ring on it').toHaveLength(1);
    expect(focusRingOk(sheet('Badge'))).toBe(false);
  });

  it('a universal focus-visible rule is refused (a target of * would make every component pass), and :is() is read as one compound', () => {
    const ring = 'outline: var(--ds-border-width-medium) solid var(--ds-color-border-focus);';
    for (const sel of [':focus-visible', '*:focus-visible', ':is(.a, *):focus-visible']) {
      expect(focusRingTargets(`${sel} { ${ring} }`), sel).toEqual([]);
      expect(focusRingOk(`${sel} { ${ring} }`), sel).toBe(false);
    }
    expect(universalFocusRings(`:focus-visible { ${ring} }`)).toEqual([':focus-visible']);
    expect(universalFocusRings(`*:focus-visible { ${ring} }`)).toEqual(['*:focus-visible']);
    expect(universalFocusRings(`.a:focus-visible { ${ring} }`)).toEqual([]);
    expect(focusRingTargets(`:is(.a, .b):focus-visible { ${ring} }`)).toEqual([':is(.a, .b)']);
    expect(focusRingTargets(`:is(.a, .b):focus-visible + .c { ${ring} }`)).toEqual([':is(.a, .b)']);
    expect(focusableWithoutRing([row(() => <button type="button" className="b">x</button>)], focusRingTargets(`:is(.a, .b):focus-visible { ${ring} }`))).toEqual([]);
    expect(focusableWithoutRing([row(() => <button type="button" className="z">x</button>)], focusRingTargets(`:is(.a, .b):focus-visible { ${ring} }`))).toHaveLength(1);
  });

  it('a ring target must name a class of the component\'s own stylesheet: a negation, a bare attribute or an element selector is a ring for whatever it matches', () => {
    const ring = 'outline: var(--ds-border-width-medium) solid var(--ds-color-border-focus);';
    const own = ['ds-card'];
    for (const sel of [':not(.x):focus-visible', '[class]:focus-visible', 'button:focus-visible', ':not(.ds-card):focus-visible', '[data-x]:focus-visible', ':is(.ds-card, button):focus-visible', '.ds-cardboard:focus-visible', '.other:focus-visible']) {
      expect(ownFocusRingTargets(`${sel} { ${ring} }`, own), sel).toEqual([]);
      expect(foreignFocusRings(`${sel} { ${ring} }`, own), sel).toEqual([sel]);
    }
    for (const sel of ['.ds-card:focus-visible', '.ds-card__x:focus-visible', '.ds-card--big:focus-visible', 'button.ds-card:focus-visible', '.ds-card:not(.x):focus-visible', ':is(.ds-card, .ds-card__y):focus-visible']) {
      expect(foreignFocusRings(`${sel} { ${ring} }`, own), sel).toEqual([]);
      expect(ownFocusRingTargets(`${sel} { ${ring} }`, own), sel).toHaveLength(1);
    }
    expect(foreignFocusRings(`:focus-visible { ${ring} }`, own), 'universal').toEqual([':focus-visible']);
    expect(classPrefixOf('IconButton')).toBe('ds-icon-button');
    expect(RING_SOURCES).toEqual({ IconButton: ['Button'] });
    expect(prefixesOf('IconButton')).toEqual(['ds-icon-button', 'ds-button']);
    expect(ringTargetsFor('IconButton'), 'the ring of an icon button is the one Button\'s sheet draws').toContain('.ds-button');
    expect(ringTargetsFor('Badge')).toEqual([]);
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
    expect(rendersInteractive(rowsOf('IconButton'))).toBe(true);
    expect(focusableWithoutRing(rowsOf('IconButton'), ringTargets)).toEqual([]);
    expect(rendersInteractive(rowsOf('Badge'))).toBe(false);
    expect(readFileSync(join(componentsDir, 'IconButton', 'IconButton.test.tsx'), 'utf8')).toContain('expectAccessibleName(');
  });
});
