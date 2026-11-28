// provenance: candidate; ttl: 2027-06-30; subject: every exported component, rendered in each state of its rows, has no positive tabindex, no autofocus, no image without alt, no unnamed control, no handler on a non-interactive element, and keeps the attributes it owns against caller props
import { render } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import * as ui from '../src/index.ts';
import { clickProbe, isRowModule, lockedFindings, makeSpy, renderedFindings, uncoveredComponents } from './support/rendered.ts';
import type { Row, Spy, SpyFactory } from './support/rendered.ts';

const rowsDir = join(dirname(fileURLToPath(import.meta.url)), 'rows');
const rowFiles = readdirSync(rowsDir).filter((f) => f.endsWith('.rows.tsx')).sort();
const modules: unknown[] = await Promise.all(rowFiles.map((f) => import(`./rows/${f.slice(0, -'.rows.tsx'.length)}.rows.tsx`)));
const ROWS: Row[] = modules.flatMap((m) => (isRowModule(m) ? [...m.rows] : []));

/** A spy factory that remembers every spy, for the click probe. */
function spies(): { factory: SpyFactory; all: { name: string; spy: Spy }[] } {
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

/** Everything the rendered checks say about one rendered example. */
async function check(make: Row['render']): Promise<string[]> {
  const { factory, all } = spies();
  const user = userEvent.setup();
  const view = render(make(factory));
  const found = renderedFindings(document.body);
  found.push(...(await clickProbe(view.container, all, user)).findings);
  return found;
}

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

  it('every row names a component the index exports', () => {
    expect(ROWS.filter((r) => typeof Reflect.get(ui, r.component) !== 'function').map((r) => `${r.component}: ${r.state}`)).toEqual([]);
  });

  for (const row of ROWS) {
    it(`${row.component} (${row.state}): rendered tree has no a11y mistake and no handler on a non-interactive element`, async () => {
      expect(await check(row.render)).toEqual([]);
    });
    if (row.locked !== undefined) {
      const locked = row.locked;
      it(`${row.component} (${row.state}): the attributes the component owns win over caller props`, () => {
        const { factory } = spies();
        const view = render(locked.opposed(factory));
        expect(lockedFindings(view.container, locked)).toEqual([]);
      });
    }
  }
});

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
  ];
  for (const [what, make] of good) {
    it(`good: ${what}`, async () => {
      expect(await check(make)).toEqual([]);
    });
  }

  it('locked attributes: a component that lets the caller override them is a finding, one that does not is not', () => {
    const locked = { selector: 'button', attrs: { 'aria-disabled': 'true' }, opposed: () => <span /> };
    const props: { 'aria-disabled'?: boolean } = { 'aria-disabled': false };
    const bad = render(<button type="button" aria-disabled="true" {...props} />);
    expect(lockedFindings(bad.container, locked).join('\n')).toMatch(/aria-disabled is "false"/);
    bad.unmount();
    const good = render(<button type="button" {...props} aria-disabled="true" />);
    expect(lockedFindings(good.container, locked)).toEqual([]);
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
