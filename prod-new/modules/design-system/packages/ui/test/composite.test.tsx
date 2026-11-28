// provenance: candidate; ttl: 2027-06-30; subject: composite widgets and overlays (the idioms of the README): key handlers are allowed on a composite container and click handlers are not, an active-descendant container frees its children from tabindex and asks for ids, rest props are found where they land (portal, nested input) and the owned attributes there hold, own callbacks are the ones whose type differs from the native prop
import { render } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { createPortal } from 'react-dom';
import { describe, expect, it } from 'vitest';
import { HANDLER_PROPS, KEY_HANDLER_PROPS } from './roles.ts';
import { declareCallbacks, ownedFindings, renderedCheck, spyBag } from './support/rendered.ts';
import type { AnyComponent, Row, SpyFactory } from './support/rendered.ts';
import { Checkbox, CheckboxSpreadLast, Dialog, DialogSpreadLast, Listbox, Tabs } from './fixtures/idioms.tsx';

type Make = (spy: SpyFactory) => ReturnType<Row['render']>;
const as = (c: unknown): AnyComponent => c as AnyComponent;
const noop = (): void => undefined;
const TABS = [
  { id: 'a', label: 'One', panel: <p>First</p> },
  { id: 'b', label: 'Two', panel: <p>Second</p> },
];

describe('the handler table is one table of event names times Capture', () => {
  it('has every event the review named, with its Capture variant', () => {
    for (const name of ['onClick', 'onClickCapture', 'onAuxClick', 'onContextMenu', 'onMouseEnter', 'onMouseLeave', 'onMouseOver', 'onMouseOut', 'onDrag', 'onDragOver', 'onDrop', 'onKeyDownCapture']) expect(HANDLER_PROPS).toContain(name);
    expect([...KEY_HANDLER_PROPS].sort()).toEqual(['onKeyDown', 'onKeyDownCapture', 'onKeyUp', 'onKeyUpCapture']);
  });
});

describe('composite widgets and the active-descendant pattern', () => {
  const bad: readonly (readonly [string, Make, RegExp])[] = [
    ['a click handler on a dialog', (spy) => <div role="dialog" aria-label="D" onClick={spy('onClick')}>Body</div>, /onClick on <div>: a pointer or click handler on a composite container \(role="dialog"\)/],
    ['a pointer handler on a tablist', (spy) => <div role="tablist" aria-label="T" onPointerDown={spy('onPointerDown')} />, /onPointerDown on <div>.*composite/],
    ['a click handler on a listbox that holds focus', (spy) => <ul role="listbox" tabIndex={0} aria-label="L" aria-activedescendant={undefined} onClick={spy('onClick')} />, /onClick on <ul>.*composite/],
    ['a capture-phase click handler on a div', (spy) => <div onClickCapture={spy('onClickCapture')}>x</div>, /onClickCapture on <div>/],
    ['a context-menu handler on a span', (spy) => <span onContextMenu={spy('onContextMenu')}>x</span>, /onContextMenu on <span>/],
    ['a hover-only handler on a span', (spy) => <span onMouseEnter={spy('onMouseEnter')}>x</span>, /onMouseEnter on <span>/],
    ['a drop handler on a div', (spy) => <div onDrop={spy('onDrop')}>x</div>, /onDrop on <div>/],
    ['an option with no tabindex and no active-descendant container', () => <ul role="listbox" aria-label="L"><li role="option" id="a">A</li></ul>, /role="option" on <li> has no tabindex/],
    ['an option under a listbox that is not focusable', () => <ul role="listbox" tabIndex={-1} aria-label="L" aria-activedescendant="a"><li role="option" id="a">A</li></ul>, /role="option" on <li> has no tabindex/],
    ['an option under a focusable listbox that carries no aria-activedescendant', () => <ul role="listbox" tabIndex={0} aria-label="L"><li role="option" id="a">A</li></ul>, /role="option" on <li> has no tabindex/],
    ['aria-activedescendant pointing at nothing', () => <ul role="listbox" tabIndex={0} aria-label="L" aria-activedescendant="ghost"><li role="option" id="a">A</li></ul>, /aria-activedescendant="ghost" on <ul> names no descendant/],
    ['an option with no id under an active-descendant container', () => <ul role="listbox" tabIndex={0} aria-label="L" aria-activedescendant={undefined}><li role="option">A</li></ul>, /role="option" on <li> has no id/],
    ['focus moved on mount outside a dialog', () => <button type="button" ref={(n) => n?.focus()}>Go</button>, /took focus on mount/],
  ];
  for (const [what, make, expected] of bad) {
    it(`bad: ${what}`, async () => {
      expect((await renderedCheck(make)).join('\n')).toMatch(expected);
    });
  }

  const good: readonly (readonly [string, Make])[] = [
    ['the scrim is a button with tabindex -1 and a label', (spy) => <div><button type="button" tabIndex={-1} aria-label="Close" onClick={spy('onClick')} /></div>],
    ['Escape on the element with role=dialog (key handlers, focus moved in)', (spy) => <div role="dialog" aria-modal="true" aria-label="D" tabIndex={-1} ref={(n) => n?.focus()} onKeyDown={spy('onKeyDown')} onKeyUp={spy('onKeyUp')} onKeyDownCapture={spy('onKeyDownCapture')}><p>Body</p></div>],
    ['a key handler on a tablist, and on each tab', (spy) => <div role="tablist" aria-label="T" onKeyDown={spy('onKeyDown')}><button type="button" role="tab" tabIndex={0} onKeyDown={spy('onKeyDown')}>One</button><button type="button" role="tab" tabIndex={-1}>Two</button></div>],
    ['a key handler on a menu, a radiogroup and a toolbar', (spy) => <div><div role="menu" aria-label="M" onKeyDown={spy('onKeyDown')}><button type="button" role="menuitem" tabIndex={-1}>One</button></div><div role="radiogroup" aria-label="R" onKeyDown={spy('onKeyDown')} /><div role="toolbar" aria-label="B" onKeyDown={spy('onKeyDown')} /></div>],
    ['a listbox with an active descendant: options without tabindex, with id and click', (spy) => <ul role="listbox" tabIndex={0} aria-label="L" aria-activedescendant="b" onKeyDown={spy('onKeyDown')}><li role="option" id="a" onClick={spy('onClick')}>A</li><li role="option" id="b" onPointerDown={spy('onPointerDown')}>B</li></ul>],
    ['an active-descendant container with nothing active yet', () => <ul role="listbox" tabIndex={0} aria-label="L" aria-activedescendant={undefined}><li role="option" id="a">A</li></ul>],
    ['a listbox that follows the roving rule', (spy) => <ul role="listbox" aria-label="L"><li role="option" tabIndex={-1} onKeyDown={spy('onKeyDown')}>A</li></ul>],
  ];
  for (const [what, make] of good) {
    it(`good: ${what}`, async () => {
      expect(await renderedCheck(make)).toEqual([]);
    });
  }

  it('Escape on the dialog element reaches the handler: a key press on the focused panel calls onClose', async () => {
    const { factory } = spyBag();
    const onClose = factory('onClose');
    const user = userEvent.setup();
    render(<Dialog open title="Settings" onClose={onClose}>Body</Dialog>);
    await user.keyboard('{Escape}');
    expect(onClose.count()).toBe(1);
  });
});

describe('the fixtures of the README idioms pass the checks a real component passes', () => {
  const spy = spyBag().factory;
  const cases: readonly (readonly [string, Make, AnyComponent])[] = [
    ['Dialog (portal, scrim button, Escape on the dialog, aria-modal, labelled by its title)', (s) => <Dialog open title="Settings" onClose={s('onClose')}><p>Body</p></Dialog>, as(Dialog)],
    ['Tabs (roving tabindex, arrow keys on the tablist)', () => <Tabs aria-label="Sections" tabs={TABS} />, as(Tabs)],
    ['Listbox (active descendant)', () => <Listbox aria-label="Fruit" options={['Apple', 'Pear']} />, as(Listbox)],
    ['Checkbox (input inside a label wrapper)', () => <Checkbox>Accept</Checkbox>, as(Checkbox)],
  ];
  for (const [what, make, component] of cases) {
    it(`${what}: rendered checks clean, owned attributes hold where rest lands`, async () => {
      expect(await renderedCheck(make)).toEqual([]);
      expect(ownedFindings(make(spy), component)).toEqual([]);
    });
  }

  it('Tabs: an arrow key moves the roving tabindex and focus', async () => {
    const user = userEvent.setup();
    const view = render(<Tabs aria-label="Sections" tabs={TABS} />);
    const [one, two] = view.getAllByRole('tab');
    expect(one?.getAttribute('tabindex')).toBe('0');
    one?.focus();
    await user.keyboard('{ArrowRight}');
    expect(two?.getAttribute('tabindex')).toBe('0');
    expect(document.activeElement).toBe(two);
  });

  it('Listbox: ArrowDown sets aria-activedescendant to the id of a child', async () => {
    const user = userEvent.setup();
    const view = render(<Listbox aria-label="Fruit" options={['Apple', 'Pear']} />);
    const list = view.getByRole('listbox');
    list.focus();
    await user.keyboard('{ArrowDown}');
    const id = list.getAttribute('aria-activedescendant');
    expect(id).not.toBeNull();
    expect(view.getAllByRole('option')[0]?.id).toBe(id);
  });
});

describe('owned attributes: found on every element that receives the rest props, a portal and a nested input included', () => {
  it('a Dialog whose rest props are spread AFTER its own attributes on the inner panel is RED; the right order is GREEN', () => {
    const { factory } = spyBag();
    const row = (D: typeof Dialog) => <D open title="Settings" onClose={factory('onClose')}>Body</D>;
    const bad = ownedFindings(row(DialogSpreadLast), as(DialogSpreadLast)).join('\n');
    expect(bad).toMatch(/aria-modal is "false" after a caller passed the opposite/);
    expect(bad).toMatch(/role is "__caller__"/);
    expect(bad).toMatch(/aria-labelledby is "__caller__"/);
    expect(ownedFindings(row(Dialog), as(Dialog))).toEqual([]);
  });

  it('a Checkbox whose input sits inside a label wrapper: the spread before type is GREEN, after it is RED', () => {
    const bad = ownedFindings(<CheckboxSpreadLast>Accept</CheckboxSpreadLast>, as(CheckboxSpreadLast)).join('\n');
    expect(bad).toMatch(/type is "submit" after a caller passed the opposite/);
    expect(ownedFindings(<Checkbox>Accept</Checkbox>, as(Checkbox))).toEqual([]);
  });

  it('a portal component is found: its host nodes are not under the render container', () => {
    const view = render(<Dialog open title="Settings" onClose={noop}>Body</Dialog>);
    expect(view.container.querySelector('[role="dialog"]')).toBeNull();
    expect(document.body.querySelector('[role="dialog"]')).not.toBeNull();
    view.unmount();
    expect(ownedFindings(<Dialog open title="Settings" onClose={noop}>Body</Dialog>, as(Dialog))).toEqual([]);
  });

  it('a component that spreads rest nowhere, or onto two elements, is a finding unless the row declares it', () => {
    const Nowhere: AnyComponent = () => <button type="button">Go</button>;
    const Twice: AnyComponent = (props) => <div {...props}><button {...props} type="button" /></div>;
    expect(ownedFindings(<Nowhere />, Nowhere).join('\n')).toMatch(/spreads the caller's rest props onto no element/);
    expect(ownedFindings(<Nowhere />, Nowhere, {}, { allow: 'none', reason: 'a fixed control' })).toEqual([]);
    expect(ownedFindings(<Twice />, Twice).join('\n')).toMatch(/onto 2 elements/);
    expect(ownedFindings(<Twice />, Twice, {}, { allow: 'several', reason: 'both are meant' })).toEqual([]);
    // a declaration for the other kind does not excuse this one
    expect(ownedFindings(<Nowhere />, Nowhere, {}, { allow: 'several', reason: 'x' }).join('\n')).toMatch(/onto no element/);
  });

  it('a component that portals to document.body with a spread on the content is found (the probe is read from the whole body)', () => {
    const Plain: AnyComponent = (props) => createPortal(<div role="note" aria-live="polite" {...props} />, document.body);
    expect(ownedFindings(<Plain />, Plain).join('\n')).toMatch(/aria-live is "__caller__"/);
  });
});

describe('own callbacks: an on* prop whose type differs from the native prop of the same name is the component\'s own', () => {
  it('a Tabs onChange(index) that replaces the native onChange must be listed; a native-typed one need not be', () => {
    interface Native {
      label: string;
      onClick?: () => void;
      onChange?: () => void;
    }
    interface Mine {
      label: string;
      onClick?: () => void;
      onChange?: (index: number) => void;
      onSelect?: () => void;
    }
    const listed = declareCallbacks<Mine, Native>()(['onChange', 'onSelect']);
    expect(listed).toEqual(['onChange', 'onSelect']);
    // @ts-expect-error onChange(index) differs from the native onChange and is not in the list
    declareCallbacks<Mine, Native>()(['onSelect']);
    // @ts-expect-error onSelect is the component's own and is not in the list
    declareCallbacks<Mine, Native>()(['onChange']);
    // onClick has the native type: no spy is demanded
    interface Same extends Native {
      extra?: string;
    }
    expect(declareCallbacks<Same, Native>()([])).toEqual([]);
  });
});
