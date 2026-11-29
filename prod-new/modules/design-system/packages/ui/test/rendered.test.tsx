// provenance: candidate; ttl: 2027-06-30; subject: every exported component, rendered in each state of its rows, has no positive tabindex, no autofocus, no image without alt, no unnamed control, no handler prop on an element outside the interactive set (read from React's props on every node under document.body), a spy for every callback it declares, and keeps the attributes it owns against caller props
import { render } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { useState } from 'react';
import { createPortal } from 'react-dom';
import { readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import * as ui from '../src/index.ts';
import { clickProbe, declareCallbacks, handlerFindings, hasReactKeys, isRowModule, makeSpy, ownedFindings, reactProps, renderedCheck, renderedFindings, spyBag, uncoveredComponents } from './support/rendered.ts';
import type { AnyComponent, Row, RowModule, SpyFactory } from './support/rendered.ts';

/** How many attributes each component may let a caller override: a new one is a review decision, not a free-text edit of a row. */
const OVERRIDABLE_COUNT: Readonly<Record<string, number>> = { Button: 1, IconButton: 1 };

const rowsDir = join(dirname(fileURLToPath(import.meta.url)), 'rows');
const rowFiles = readdirSync(rowsDir).filter((f) => f.endsWith('.rows.tsx')).sort();
const modules: unknown[] = await Promise.all(rowFiles.map((f) => import(`./rows/${f.slice(0, -'.rows.tsx'.length)}.rows.tsx`)));
const ROW_MODULES: RowModule[] = modules.filter(isRowModule);
const ROWS: Row[] = ROW_MODULES.flatMap((m) => [...m.rows]);

/** The exported component a row names, as something the owned-attribute check can render again with other props. */
function componentOf(name: string): AnyComponent {
  const c: unknown = Reflect.get(ui, name);
  if (typeof c !== 'function') throw new Error(`${name} is not an exported function component`);
  return c as AnyComponent;
}

const spies = spyBag;
const check = renderedCheck;

describe('every exported component has rows, and every row is clean when rendered', () => {
  it('the row files are found and every one exports a well-formed rows list', () => {
    expect(rowFiles).toContain('Button.rows.tsx');
    expect(modules.every(isRowModule)).toBe(true);
    expect(ROWS.length).toBeGreaterThanOrEqual(8);
  });

  it('every component exported from src/index.ts has at least one row (test/rows/<Name>.rows.tsx)', () => {
    expect(uncoveredComponents(ui, ROWS)).toEqual([]);
    expect(Object.keys(ui)).toContain('Button');
  });

  it('every rows file lists the callbacks it passes a spy for, and a row of that file creates a spy named for each', () => {
    expect(ROW_MODULES.length).toBe(rowFiles.length);
    for (const [i, m] of ROW_MODULES.entries()) {
      const names = new Set<string>();
      for (const r of m.rows) r.render((name) => (names.add(name), makeSpy()));
      expect(m.callbacks.filter((c) => !names.has(c)), `${rowFiles[i] ?? ''}: callbacks with no spy in any row`).toEqual([]);
    }
  });

  it('every row names a component the index exports', () => {
    expect(ROWS.filter((r) => typeof Reflect.get(ui, r.component) !== 'function').map((r) => `${r.component}: ${r.state}`)).toEqual([]);
  });

  for (const row of ROWS) {
    it(`${row.component} (${row.state}): rendered tree has no a11y mistake and no handler on a non-interactive element`, async () => {
      expect(await check(row.render)).toEqual([]);
    });
    it(`${row.component} (${row.state}): the attributes the component owns win over caller props`, () => {
      const { factory } = spies();
      expect(ownedFindings(row.render(factory), componentOf(row.component), overridableOf(row), row.restLanding)).toEqual([]);
    });
  }

  it('the overridable attributes are declared once per component, with a reason, and counted', () => {
    const declared = Object.fromEntries(ROW_MODULES.flatMap((m) => Object.entries(m.overridable)).map(([c, table]) => [c, Object.keys(table).length]));
    expect(declared).toEqual(OVERRIDABLE_COUNT);
    for (const m of ROW_MODULES) {
      const used = new Set(m.rows.flatMap((r) => (r.overridable ?? []).map((a) => `${r.component}.${a}`)));
      for (const [c, table] of Object.entries(m.overridable)) for (const a of Object.keys(table)) expect(used.has(`${c}.${a}`), `${c}.${a} is declared overridable and no row uses it`).toBe(true);
    }
  });
});

/** The overridable attributes a row names, each with the reason its rows file declared once for the component. */
function overridableOf(row: Row): Record<string, string> {
  const table = ROW_MODULES.map((m) => m.overridable[row.component]).find((t) => t !== undefined) ?? {};
  const out: Record<string, string> = {};
  for (const a of row.overridable ?? []) {
    const reason = table[a];
    if (reason === undefined) throw new Error(`${row.component}: row "${row.state}" lists ${a} as overridable, but the rows file's overridable table has no entry for it`);
    out[a] = reason;
  }
  return out;
}

/** Silent for a click probe that only watches the spies a row passes in: the handlers are read from React's props instead. */
function Toggle() {
  const [open, setOpen] = useState(false);
  return (
    <div>
      <div onClick={() => setOpen(!open)}>Details</div>
      {open ? <p>More</p> : null}
    </div>
  );
}
function Scrim({ onClose }: { onClose: () => void }) {
  return createPortal(<div className="scrim" onClick={onClose} />, document.body);
}

describe('the rendered checks bite: a bad example is a finding, a good one is not', () => {
  const bad: readonly (readonly [string, (spy: SpyFactory) => ReturnType<Row['render']>, RegExp])[] = [
    ['a clickable div', (spy) => <div onClick={spy('onClick')}>Open</div>, /click on <div> fired onClick/],
    ['a div that acts on mousedown only', (spy) => <div onMouseDown={spy('onMouseDown')}>Open</div>, /fired onMouseDown/],
    ['a span that acts on pointerdown only', (spy) => <span onPointerDown={spy('onPointerDown')}>Open</span>, /fired onPointerDown/],
    ['a clickable wrapper around a real button', (spy) => <div onClick={spy('onClick')}><button type="button">Go</button></div>, /click on <div> fired onClick/],
    ['a focusable div with no role that acts on click', (spy) => <div tabIndex={0} onClick={spy('onClick')}>Open</div>, /fired onClick/],
    ['tabIndex 5', () => <button type="button" tabIndex={5}>Go</button>, /tabindex 5/],
    ['autoFocus', () => <input aria-label="Name" autoFocus />, /autofocus/],
    ['an image without alt', () => <img src="x.png" />, /no alt attribute/],
    ['a button with no name', () => <button type="button" />, /button <button> has no accessible name/],
    ['a button named only by a hidden icon', () => <button type="button"><span aria-hidden="true">x</span></button>, /no accessible name/],
    ['a role=button div with no name', () => <div role="button" tabIndex={0} />, /no accessible name/],
    ['an internal-state toggle on a div (no spy involved)', () => <Toggle />, /onClick on <div>/],
    ['a dialog scrim in a portal on document.body', (spy) => <Scrim onClose={spy('onClose')} />, /onClick on <div class="scrim">/],
    ['a clear icon inside a label', (spy) => <label>Email<input /><span onClick={spy('onClick')}>x</span></label>, /onClick on <span>/],
    ['a handler on a label itself', (spy) => <label onClick={spy('onClick')}>Email<input /></label>, /onClick on <label>/],
    ['a role=button div with no tabindex', () => <div role="button">Go</div>, /role="button" on <div> has no tabindex/],
    ['a key-only handler on a focusable div with no role', (spy) => <div tabIndex={0} onKeyDown={spy('onKeyDown')}>Go</div>, /onKeyDown on <div>/],
    ['a touch handler on a span', (spy) => <span onTouchStart={spy('onTouchStart')}>x</span>, /onTouchStart on <span>/],
    ['an anchor with no href and a handler', (spy) => <a onClick={spy('onClick')}>Go</a>, /onClick on <a>/],
    ['an input with no label', () => <input type="text" />, /textbox <input> has no accessible name/],
  ];
  for (const [what, make, expected] of bad) {
    it(`bad: ${what}`, async () => {
      expect((await check(make)).join('\n')).toMatch(expected);
    });
  }

  const good: readonly (readonly [string, (spy: SpyFactory) => ReturnType<Row['render']>])[] = [
    ['a button with a handler', (spy) => <button type="button" onClick={spy('onClick')}>Go</button>],
    ['a role=button div with a name, tabindex 0 and a handler', (spy) => <div role="button" tabIndex={0} onClick={spy('onClick')}>Go</div>],
    ['a link with a handler', (spy) => <a href="/x" onClick={spy('onClick')}>Go</a>],
    ['a label and its input', (spy) => <label>Name<input onChange={spy('onChange')} onClick={spy('onClick')} /></label>],
    ['an image with alt, and a decorative one', () => <div><img src="x.png" alt="Logo" /><img src="y.png" alt="" /></div>],
    ['tabindex 0 and -1', () => <div><button type="button" tabIndex={-1}>A</button><div tabIndex={0}>B</div></div>],
    ['a hidden icon next to text', () => <button type="button"><span aria-hidden="true">x</span>Save</button>],
    ['a labelled input', () => <input aria-label="Name" />],
    ['status and tooltip elements with no handler', () => <div><span role="status">Loading</span><div role="tooltip">Hint</div></div>],
    ['a native button, link and input with every kind of handler', (spy) => <div><button type="button" onKeyDown={spy('onKeyDown')} onMouseUp={spy('onMouseUp')} onTouchEnd={spy('onTouchEnd')}>Go</button><a href="/x" onPointerUp={spy('onPointerUp')}>Link</a><input aria-label="Name" onKeyUp={spy('onKeyUp')} onKeyPress={spy('onKeyPress')} /></div>],
    ['a clear button inside a label', (spy) => <label>Email<input /><button type="button" aria-label="Clear" onClick={spy('onClick')}>x</button></label>],
    ['a roving tabindex on a widget role', (spy) => <div role="tab" tabIndex={-1} onKeyDown={spy('onKeyDown')}>One</div>],
  ];
  for (const [what, make] of good) {
    it(`good: ${what}`, async () => {
      expect(await check(make)).toEqual([]);
    });
  }

  it('React keeps its props and fiber keys on host nodes (the handler and owned-attribute checks read them: a React release that drops them must turn this RED)', () => {
    const fn = (): void => undefined;
    const view = render(<button type="button" onClick={fn}>Go</button>);
    const el = view.container.querySelector('button');
    expect(el).not.toBeNull();
    expect(el !== null && hasReactKeys(el)).toBe(true);
    expect(el === null ? undefined : reactProps(el)?.['onClick']).toBe(fn);
    // and the walk says so out loud when it can see nothing, instead of reporting a clean tree
    const plain = document.createElement('div');
    plain.append(document.createElement('span'));
    view.unmount();
    document.body.append(plain);
    expect(handlerFindings(document).join('\n')).toMatch(/props key was not found/);
    plain.remove();
  });

  it('owned attributes: a component that lets a caller override one is a finding, one that does not is not, an overridable one is declared', () => {
    const Bad: AnyComponent = (props) => <button type="button" aria-disabled="true" {...props} />;
    const Good: AnyComponent = (props) => <button {...props} type="button" aria-disabled="true" />;
    const Stub: AnyComponent = (props) => <button {...props} type={props['type'] === 'submit' ? 'submit' : 'button'} />;
    const row = (C: AnyComponent) => <C>Go</C>;
    expect(ownedFindings(row(Bad), Bad).join('\n')).toMatch(/aria-disabled is "false" after a caller passed the opposite/);
    expect(ownedFindings(row(Bad), Bad).join('\n')).toMatch(/type is "submit"/);
    expect(ownedFindings(row(Good), Good)).toEqual([]);
    expect(ownedFindings(row(Stub), Stub).join('\n')).toMatch(/type is "submit"/);
    expect(ownedFindings(row(Stub), Stub, { type: 'a default' })).toEqual([]);
    expect(ownedFindings(<div />, Good).join('\n')).toMatch(/no root element/);
  });

  it('owned attributes the caller passed are not owned: an aria-label the caller gave may be anything', () => {
    const Pass: AnyComponent = (props) => <button type="button" {...props} />;
    expect(ownedFindings(<Pass aria-label="Close" disabled />, Pass, { type: 'default' })).toEqual([]);
  });

  it('callbacks: a component-declared on* prop with no spy in the list does not compile, and a list entry that is not a prop does not either', () => {
    interface Fake {
      label: string;
      onClear?: () => void;
      onOpen?: () => void;
      onClick?: () => void;
    }
    const complete = declareCallbacks<Fake, { label: string; onClick?: () => void }>()(['onClear', 'onOpen']);
    expect(complete).toEqual(['onClear', 'onOpen']);
    // @ts-expect-error onOpen is declared by Fake itself and has no spy in the list
    declareCallbacks<Fake, { label: string; onClick?: () => void }>()(['onClear']);
    // @ts-expect-error onNope is not a prop of Fake
    declareCallbacks<Fake, { label: string }>()(['onNope', 'onClear', 'onOpen']);
  });

  it('coverage: an export with no row is reported, and a non-component export is not', () => {
    const rows: Row[] = [{ component: 'Button', state: 's', render: () => <span /> }];
    expect(uncoveredComponents({ Button: () => null, Ghost: () => null, BUTTON_SIZES: ['sm'], helper: () => null }, rows)).toEqual(['Ghost']);
  });

  it('the click probe presses something: a plain wrapper with a button inside is clicked', async () => {
    const { factory, all } = spies();
    const view = render(<div><button type="button" onClick={factory('onClick')}>Go</button></div>);
    expect((await clickProbe(view.container, all, userEvent.setup())).clicked).toBeGreaterThanOrEqual(1);
  });
});
