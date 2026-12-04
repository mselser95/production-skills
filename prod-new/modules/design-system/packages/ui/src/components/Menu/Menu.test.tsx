// provenance: candidate; ttl: 2027-06-30; subject: Menu follows the W3C ARIA Authoring Practices Menu Button pattern (trigger attributes, role menu of menuitems, open/close/navigation keys, type-ahead, focus return, outside press, disabled items that stay focusable) and its stylesheet stacks the list above later siblings and keeps the current item visible in forced colours; pinning: true
import { fireEvent, render, screen } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { StrictMode, createRef } from 'react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { expectAccessibleName } from '../../../test/support/a11y.ts';
import { parseCss, stripCss } from '../../../test/css.ts';
import { Menu } from './Menu.tsx';

const make = () => {
  const spies = { rename: vi.fn(), duplicate: vi.fn(), delete: vi.fn(), archive: vi.fn() };
  const items = [
    { id: 'rename', label: 'Rename', onSelect: spies.rename },
    { id: 'duplicate', label: 'Duplicate', onSelect: spies.duplicate, disabled: true },
    { id: 'delete', label: 'Delete', onSelect: spies.delete },
    { id: 'archive', label: 'Archive', onSelect: spies.archive },
  ];
  return { spies, items };
};
const setup = () => {
  const { spies, items } = make();
  const user = userEvent.setup();
  const view = render(
    <div>
      <Menu items={items}>Actions</Menu>
      <button type="button">Elsewhere</button>
    </div>,
  );
  const trigger = screen.getByRole('button', { name: 'Actions' });
  return { spies, user, trigger, view };
};
const labelOf = (el: Element | null): string => el?.textContent ?? '';
const item = (name: string): HTMLElement => screen.getByRole('menuitem', { name });
const focused = (): Element | null => document.activeElement;

afterEach(() => vi.restoreAllMocks());

describe('the trigger', () => {
  it('is a native button with aria-haspopup="menu", aria-expanded="false" and no aria-controls while closed', () => {
    const { trigger } = setup();
    expect(trigger.tagName).toBe('BUTTON');
    expect(trigger.getAttribute('type')).toBe('button');
    expect(trigger.getAttribute('aria-haspopup')).toBe('menu');
    expect(trigger.getAttribute('aria-expanded')).toBe('false');
    expect(trigger.hasAttribute('aria-controls')).toBe(false);
    expect(screen.queryByRole('menu')).toBeNull();
    expectAccessibleName(trigger, 'Actions');
  });

  it('is named by aria-label or aria-labelledby when it has no text', () => {
    const { items } = make();
    render(<Menu items={items} aria-label="More actions">...</Menu>);
    expectAccessibleName(screen.getByRole('button', { name: 'More actions' }), 'More actions');
    render(
      <>
        <span id="lbl">Row options</span>
        <Menu items={items} aria-labelledby="lbl" />
      </>,
    );
    expectAccessibleName(screen.getByRole('button', { name: 'Row options' }), 'Row options');
  });

  it('reports once in development when it ends up with no name, and still renders', () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const { items } = make();
    render(<Menu items={items}>{''}</Menu>);
    expect(error).toHaveBeenCalledTimes(1);
    expect(screen.getByRole('button')).toBeTruthy();
  });

  it("keeps every owned attribute out of a caller's reach, open or closed: type, role, aria-haspopup, aria-expanded, aria-controls, aria-owns, aria-activedescendant", async () => {
    const { items } = make();
    const user = userEvent.setup();
    // the types forbid these props; a script that passes them anyway must not win
    const hostile = { type: 'submit', role: 'tab', 'aria-haspopup': 'dialog', 'aria-expanded': 'true', 'aria-controls': 'x', 'aria-owns': 'y', 'aria-activedescendant': 'z' };
    render(
      <Menu items={items} {...hostile}>
        Actions
      </Menu>,
    );
    const trigger = screen.getByRole('button', { name: 'Actions' });
    const read = () => ({
      type: trigger.getAttribute('type'),
      role: trigger.getAttribute('role'),
      haspopup: trigger.getAttribute('aria-haspopup'),
      expanded: trigger.getAttribute('aria-expanded'),
      controls: trigger.getAttribute('aria-controls'),
      owns: trigger.getAttribute('aria-owns'),
      active: trigger.getAttribute('aria-activedescendant'),
    });
    expect(read()).toEqual({ type: 'button', role: null, haspopup: 'menu', expanded: 'false', controls: null, owns: null, active: null });
    await user.click(trigger);
    expect(read()).toEqual({ type: 'button', role: null, haspopup: 'menu', expanded: 'true', controls: screen.getByRole('menu').id, owns: null, active: null });
  });

  it('forwards ref, className and other attributes to the trigger and honours disabled', () => {
    const { items } = make();
    const ref = createRef<HTMLButtonElement>();
    render(
      <Menu items={items} ref={ref} className="mine" data-x="1" disabled>
        Actions
      </Menu>,
    );
    const trigger = screen.getByRole('button', { name: 'Actions' });
    expect(ref.current).toBe(trigger);
    expect(trigger.classList.contains('ds-menu__trigger')).toBe(true);
    expect(trigger.classList.contains('mine')).toBe(true);
    expect(trigger.getAttribute('data-x')).toBe('1');
    expect(trigger.matches(':disabled')).toBe(true);
  });

  it('runs the caller handlers first and leaves an event they cancel alone', async () => {
    const { items } = make();
    const user = userEvent.setup();
    render(
      <Menu items={items} onClick={(e) => e.preventDefault()}>
        Actions
      </Menu>,
    );
    await user.click(screen.getByRole('button', { name: 'Actions' }));
    expect(screen.queryByRole('menu')).toBeNull();
  });

  it('works under StrictMode', async () => {
    const { items } = make();
    const user = userEvent.setup();
    render(
      <StrictMode>
        <Menu items={items}>Actions</Menu>
      </StrictMode>,
    );
    await user.click(screen.getByRole('button', { name: 'Actions' }));
    expect(focused()).toBe(item('Rename'));
  });
});

describe('opening', () => {
  it('sets aria-expanded and aria-controls (the menu id) and renders a role="menu" named by the trigger, of role="menuitem" items', async () => {
    const { user, trigger } = setup();
    await user.click(trigger);
    const menu = screen.getByRole('menu', { name: 'Actions' });
    expect(trigger.getAttribute('aria-expanded')).toBe('true');
    expect(trigger.getAttribute('aria-controls')).toBe(menu.id);
    expect(menu.id).not.toBe('');
    expect(screen.getAllByRole('menuitem').map(labelOf)).toEqual(['Rename', 'Duplicate', 'Delete', 'Archive']);
    for (const el of screen.getAllByRole('menuitem')) expect(el.getAttribute('tabindex')).toBe('-1');
  });

  it.each([
    ['Enter', '{Enter}'],
    ['Space', ' '],
    ['ArrowDown', '{ArrowDown}'],
  ])('%s on the trigger opens the menu and focuses the first item', async (_name, keys) => {
    const { user, trigger } = setup();
    trigger.focus();
    await user.keyboard(keys);
    expect(trigger.getAttribute('aria-expanded')).toBe('true');
    expect(focused()).toBe(item('Rename'));
  });

  it('ArrowUp on the trigger opens the menu on the last item', async () => {
    const { user, trigger } = setup();
    trigger.focus();
    await user.keyboard('{ArrowUp}');
    expect(focused()).toBe(item('Archive'));
  });

  it('a second click on the trigger closes it', async () => {
    const { user, trigger } = setup();
    await user.click(trigger);
    await user.click(trigger);
    expect(screen.queryByRole('menu')).toBeNull();
    expect(trigger.getAttribute('aria-expanded')).toBe('false');
    expect(trigger.hasAttribute('aria-controls')).toBe(false);
  });
});

describe('keys inside the menu', () => {
  it('ArrowDown and ArrowUp move between items and wrap', async () => {
    const { user, trigger } = setup();
    await user.click(trigger);
    await user.keyboard('{ArrowDown}');
    expect(focused()).toBe(item('Duplicate'));
    await user.keyboard('{ArrowDown}{ArrowDown}');
    expect(focused()).toBe(item('Archive'));
    await user.keyboard('{ArrowDown}');
    expect(focused()).toBe(item('Rename'));
    await user.keyboard('{ArrowUp}');
    expect(focused()).toBe(item('Archive'));
    await user.keyboard('{ArrowUp}');
    expect(focused()).toBe(item('Delete'));
  });

  it('Home and End go to the first and last item', async () => {
    const { user, trigger } = setup();
    await user.click(trigger);
    await user.keyboard('{End}');
    expect(focused()).toBe(item('Archive'));
    await user.keyboard('{Home}');
    expect(focused()).toBe(item('Rename'));
  });

  it('a printable character moves to the next item that starts with it, case-insensitively, wrapping, and stays put with no match', async () => {
    const { user, trigger } = setup();
    await user.click(trigger);
    await user.keyboard('a');
    expect(focused()).toBe(item('Archive'));
    await user.keyboard('D');
    expect(focused()).toBe(item('Duplicate'));
    await user.keyboard('d');
    expect(focused()).toBe(item('Delete'));
    await user.keyboard('d');
    expect(focused()).toBe(item('Duplicate'));
    await user.keyboard('r');
    expect(focused()).toBe(item('Rename'));
    await user.keyboard('z');
    expect(focused()).toBe(item('Rename'));
  });

  it('a modified character is not type-ahead', async () => {
    const { user, trigger } = setup();
    await user.click(trigger);
    await user.keyboard('{Control>}a{/Control}');
    expect(focused()).toBe(item('Rename'));
  });
});

describe('closing', () => {
  it('Escape closes the menu and returns focus to the trigger', async () => {
    const { user, trigger } = setup();
    await user.click(trigger);
    expect(focused()).toBe(item('Rename'));
    await user.keyboard('{Escape}');
    expect(screen.queryByRole('menu')).toBeNull();
    expect(focused()).toBe(trigger);
    expect(trigger.getAttribute('aria-expanded')).toBe('false');
  });

  it('Tab closes the menu and focus goes on from the trigger, not into the page start', async () => {
    const { user, trigger } = setup();
    await user.click(trigger);
    await user.tab();
    expect(screen.queryByRole('menu')).toBeNull();
    expect(focused()).toBe(screen.getByRole('button', { name: 'Elsewhere' }));
    expect(trigger.getAttribute('aria-expanded')).toBe('false');
  });

  it('a press outside closes the menu and does not take focus back', async () => {
    const { user, trigger } = setup();
    await user.click(trigger);
    await user.click(screen.getByRole('button', { name: 'Elsewhere' }));
    expect(screen.queryByRole('menu')).toBeNull();
    expect(focused()).toBe(screen.getByRole('button', { name: 'Elsewhere' }));
  });

  it('a press inside the menu does not close it', async () => {
    const { user, trigger } = setup();
    await user.click(trigger);
    fireEvent.pointerDown(screen.getByRole('menu'));
    expect(screen.getByRole('menu').isConnected).toBe(true);
    expect(trigger.getAttribute('aria-expanded')).toBe('true');
  });
});

describe('items', () => {
  it('a click calls onSelect once, closes the menu and returns focus to the trigger', async () => {
    const { spies, user, trigger } = setup();
    await user.click(trigger);
    await user.click(item('Delete'));
    expect(spies.delete).toHaveBeenCalledTimes(1);
    expect(screen.queryByRole('menu')).toBeNull();
    expect(focused()).toBe(trigger);
  });

  it.each([
    ['Enter', '{Enter}'],
    ['Space', ' '],
  ])('%s on an item activates it', async (_name, keys) => {
    const { spies, user, trigger } = setup();
    await user.click(trigger);
    await user.keyboard(keys);
    expect(spies.rename).toHaveBeenCalledTimes(1);
    expect(screen.queryByRole('menu')).toBeNull();
    expect(focused()).toBe(trigger);
  });

  it('a disabled item is announced aria-disabled, stays in the arrow order and is never activated', async () => {
    const { spies, user, trigger } = setup();
    await user.click(trigger);
    const disabled = item('Duplicate');
    expect(disabled.getAttribute('aria-disabled')).toBe('true');
    expect(disabled.matches(':disabled')).toBe(false);
    expect(item('Rename').hasAttribute('aria-disabled')).toBe(false);
    await user.keyboard('{ArrowDown}');
    expect(focused()).toBe(disabled);
    await user.keyboard('{Enter}');
    await user.click(disabled);
    expect(spies.duplicate).not.toHaveBeenCalled();
    expect(screen.getByRole('menu').isConnected).toBe(true);
    expect(focused()).toBe(disabled);
  });

  it('an empty list opens an empty menu and Escape still closes it', async () => {
    const user = userEvent.setup();
    render(<Menu items={[]}>Actions</Menu>);
    const trigger = screen.getByRole('button', { name: 'Actions' });
    await user.click(trigger);
    expect(screen.getByRole('menu').isConnected).toBe(true);
    fireEvent.keyDown(screen.getByRole('menu'), { key: 'ArrowDown' });
    fireEvent.keyDown(screen.getByRole('menu'), { key: 'Escape' });
    expect(screen.queryByRole('menu')).toBeNull();
    expect(focused()).toBe(trigger);
  });
});

// A CSS-text test, not a rendering test: it pins what the stylesheet says, not what a browser draws.
describe('the stylesheet', () => {
  const css = readFileSync(join(dirname(fileURLToPath(import.meta.url)), 'Menu.css'), 'utf8');
  const decls = parseCss(stripCss(css)).decls;
  // stripCss blanks string contents, so an attribute selector is matched up to its `=`
  const find = (selector: string, prop: string, inForced: boolean) =>
    decls.find((d) => d.selector.split(/\s*,\s*/).some((part) => part === selector || (selector.endsWith('=') && part.startsWith(selector))) && d.prop === prop && d.atRules.some((a) => a.includes('forced-colors')) === inForced)?.value;

  it('the open list is stacked at the theme dropdown level, so a later positioned sibling cannot cover it', () => {
    expect(find('.ds-menu__list', 'position', false)).toBe('absolute');
    expect(find('.ds-menu__list', 'z-index', false)).toBe('var(--ds-z-index-dropdown)');
  });

  it('in forced colours the current item (focused, also by mouse) has an outline in a system colour, the open trigger a thicker border and a disabled item the disabled-text colour', () => {
    expect(find('.ds-menu__item:focus', 'outline', true)).toBe('var(--ds-border-width-medium) solid CanvasText');
    expect(find('.ds-menu__trigger[aria-expanded=', 'border-width', true)).toBe('var(--ds-border-width-medium)');
    expect(find('.ds-menu__item[aria-disabled=', 'color', true)).toBe('GrayText');
  });
});
