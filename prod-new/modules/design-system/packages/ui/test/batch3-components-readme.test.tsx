// provenance: candidate; ttl: 2027-06-30; subject: the README sections of Progress, AppBar, DataTable, Tabs and Menu state what the code does (each "not props" row lists exactly the keys the props type omits; the claims about run-time behaviour are run: Progress clamps and goes indeterminate and states its pulse limit, AppBar falls back to a paragraph and to static, DataTable sorts null last in both directions without touching its rows, Tabs reports a click on the fallback tab, Menu focuses the trigger before onSelect and on Escape); the four parts every section has are checked in test/components-readme.test.ts
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { fireEvent, render, screen } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { AppBar, DataTable, Menu, Progress, Tabs } from '../src/index.ts';
import type { DataTableColumn } from '../src/index.ts';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const readme = readFileSync(join(root, 'README.md'), 'utf8').replace(/```[\s\S]*?```/g, '');

function section(name: string): string {
  const m = new RegExp(`^## ${name}\\n([\\s\\S]*?)(?=^## |$(?![\\s\\S]))`, 'm').exec(readme);
  return m?.[1] ?? '';
}
const flat = (name: string): string => section(name).replace(/\s+/g, ' ');

/** The keys of the README row whose second cell is `not props`. */
function notProps(name: string): string[] {
  const row = section(name).split('\n').find((line) => /\|\s*not props\s*\|/.test(line)) ?? '';
  const first = row.split(/(?<!\\)\|/)[1] ?? '';
  return [...first.matchAll(/`([^`]+)`/g)].map((m) => m[1] ?? '').sort();
}

/** The string keys the component's props type removes with `Omit<..., 'a' | 'b'>`, read from its source (the type may be generic). */
function omitted(name: string, typeName: string): string[] {
  const src = readFileSync(join(root, 'src', 'components', name, `${name}.tsx`), 'utf8');
  const decl = new RegExp(`type ${typeName}(?:<.*?>)?\\s*=\\s*Omit<[^,]+,\\s*([^>]+)>`).exec(src)?.[1] ?? '';
  return [...decl.matchAll(/'([^']+)'/g)].map((m) => m[1] ?? '').sort();
}

/** Both lists must be non-empty: an empty pair would be equal and prove nothing. `put` is what the type omits and declares again as a prop; `typeOnly` is what the type refuses without a string key in the Omit. */
function sameKeys(name: string, typeName: string, put: string[], typeOnly: string[] = []): void {
  const inReadme = notProps(name);
  const inType = [...omitted(name, typeName).filter((k) => !put.includes(k)), ...typeOnly].sort();
  expect(inReadme.length, `${name}: the README "not props" row was not found or lists nothing`).toBeGreaterThan(0);
  expect(omitted(name, typeName).length, `${name}: no omitted key was read from ${typeName}`).toBeGreaterThan(0);
  expect(inReadme).toEqual(inType);
}

describe('README: each "not props" row lists exactly the keys the props type omits', () => {
  it('Progress (value, max and the two names are omitted and declared again)', () => {
    sameKeys('Progress', 'ProgressProps', ['value', 'max', 'aria-label', 'aria-labelledby']);
  });

  it('AppBar', () => {
    sameKeys('AppBar', 'AppBarBase', []);
  });

  it('DataTable', () => {
    sameKeys('DataTable', 'DataTableProps', []);
  });

  it('Tabs (defaultValue is omitted and declared again)', () => {
    sameKeys('Tabs', 'TabsProps', ['defaultValue']);
  });

  it('Menu (children is declared again; the raw-markup prop is omitted by a mapped key, found by its shape)', () => {
    const src = readFileSync(join(root, 'src', 'components', 'Menu', 'Menu.tsx'), 'utf8');
    expect(src, 'the type still removes a key found by its InnerHTML shape').toContain('`${string}InnerHTML`');
    sameKeys('Menu', 'MenuProps', ['children'], ['dangerouslySetInnerHTML']);
  });
});

describe('README: Progress says what the bar does, and states the limit of its pulse', () => {
  const quiet = () => vi.spyOn(console, 'error').mockImplementation(() => undefined);
  afterEach(() => vi.restoreAllMocks());
  const bar = (props: Record<string, unknown>): HTMLProgressElement => {
    const { container } = render(<Progress aria-label="Load" {...(props as object)} />);
    const el = container.querySelector('progress');
    if (el === null) throw new Error('no progress element');
    return el;
  };

  it('a value is clamped into 0..max; null, NaN and no value write no value attribute', () => {
    expect(bar({ value: 150 }).getAttribute('value')).toBe('100');
    expect(bar({ value: -5 }).getAttribute('value')).toBe('0');
    expect(bar({ value: 5, max: 10 }).getAttribute('max')).toBe('10');
    for (const value of [null, Number.NaN, undefined]) expect(bar({ value }).hasAttribute('value'), String(value)).toBe(false);
    const text = flat('Progress');
    expect(text).toContain('clamped into `0` to `max`');
    expect(text).toContain('`undefined`, `null`, `NaN` and a non-finite number all mean indeterminate');
  });

  it('a max that is not a finite number above 0 is 100 and reported once; aria-valuetext only while determinate', () => {
    const err = quiet();
    expect(bar({ value: 1, max: 0 }).getAttribute('max')).toBe('100');
    expect(err).toHaveBeenCalledTimes(1);
    expect(bar({ value: 3, 'aria-valuetext': '3 of 10' }).getAttribute('aria-valuetext')).toBe('3 of 10');
    expect(bar({ 'aria-valuetext': '3 of 10' }).hasAttribute('aria-valuetext')).toBe(false);
    expect(flat('Progress')).toContain('replaced by 100 and reported once in development');
  });

  it('role and the aria-value* attributes are dropped from a cast; children is refused by the type only', () => {
    const el = bar({ value: 5, role: 'alert', 'aria-valuenow': 9, 'aria-valuemin': 3, 'aria-valuemax': 99, children: 'fallback' });
    for (const attr of ['role', 'aria-valuenow', 'aria-valuemin', 'aria-valuemax']) expect(el.hasAttribute(attr), attr).toBe(false);
    expect(el.textContent, 'a cast child lands inside the progress, as the README says').toBe('fallback');
    expect(flat('Progress')).toContain('`children` is refused by the type only');
  });

  it('the README states the measured limit of the pulse, and the stylesheet carries the same numbers', () => {
    const text = flat('Progress');
    for (const phrase of ['3:1 or more against the page, raised and sunken surfaces ONLY', 'about 2.1 to 2.4:1', 'on a pressed surface about 2.4:1', '`CanvasText`', '2.94:1', '`prefers-reduced-motion: reduce`']) expect(text, phrase).toContain(phrase);
    const css = readFileSync(join(root, 'src', 'components', 'Progress', 'Progress.css'), 'utf8');
    expect(css).toContain('opacity: 0.8');
    expect(css).toContain('about 2.1 to 2.4:1 and on a pressed surface about 2.4:1');
    expect(css).toContain('2.94:1');
  });
});

describe('README: AppBar', () => {
  it('the order is start, heading, middle, end; an empty start or end has no wrapper', () => {
    const { container } = render(<AppBar start="S" heading="Title" headingLevel={2} end="E">mid</AppBar>);
    const names = [...(container.firstElementChild?.children ?? [])].map((c) => c.className);
    expect(names).toEqual(['ds-app-bar__start', 'ds-app-bar__title', 'ds-app-bar__middle', 'ds-app-bar__end']);
    expect(container.querySelector('h2')?.textContent).toBe('Title');
    const bare = render(<AppBar start="" end={null}>mid</AppBar>).container;
    expect([...(bare.firstElementChild?.children ?? [])].map((c) => c.className)).toEqual(['ds-app-bar__middle']);
    expect(flat('AppBar')).toContain('`start`, `heading`, the children (the middle, which takes the free space), `end`');
  });

  it('a level outside 1 to 6 is a <p> and keeps its text', () => {
    const { container } = render(<AppBar {...({ heading: 'Odd', headingLevel: 9 } as object)} />);
    expect(container.querySelector('p.ds-app-bar__title')?.textContent).toBe('Odd');
    expect(container.querySelector('h1,h2,h3,h4,h5,h6')).toBeNull();
    expect(flat('AppBar')).toContain('renders the title as a `<p>`');
  });

  it('sticky adds its class and data-position; any other position is static; role is dropped from a cast', () => {
    const el = (props: object) => render(<AppBar {...props} />).container.firstElementChild;
    expect(el({ position: 'sticky' })?.className).toContain('ds-app-bar--sticky');
    expect(el({ position: 'sticky' })?.getAttribute('data-position')).toBe('sticky');
    const odd = el({ position: 'fixed', role: 'alert' });
    expect(odd?.getAttribute('data-position')).toBe('static');
    expect(odd?.className).not.toContain('sticky');
    expect(odd?.hasAttribute('role'), 'role').toBe(false);
    expect(odd?.tagName).toBe('HEADER');
    expect(flat('AppBar')).toContain('any other value is treated as `static`');
    const css = readFileSync(join(root, 'src', 'components', 'AppBar', 'AppBar.css'), 'utf8');
    expect(css).toContain('z-index: var(--ds-z-index-sticky)');
    expect(flat('AppBar')).toContain('`--ds-z-index-sticky`');
  });
});

describe('README: DataTable', () => {
  interface Item { id: string; name: string | null | undefined; n: number | null }
  const columns: DataTableColumn<Item>[] = [
    { key: 'name', header: 'Name', sortable: true },
    { key: 'n', header: 'N', sortable: true, align: 'end' },
  ];
  const rows: Item[] = [
    { id: 'a', name: 'b', n: 2 },
    { id: 'b', name: null, n: null },
    { id: 'c', name: 'a', n: 10 },
    { id: 'd', name: undefined, n: 1 },
  ];
  const order = (container: HTMLElement): string[] => [...container.querySelectorAll('tbody tr')].map((tr) => tr.querySelector('td')?.textContent ?? '');
  const table = (props: object = {}) => render(<DataTable caption="Items" columns={columns} rows={rows} getRowKey={(r) => r.id} {...props} />).container;

  it('null and undefined sort last in BOTH directions, and the rows are not touched', () => {
    const frozen = Object.freeze(rows.map((r) => Object.freeze({ ...r })));
    const before = frozen.map((r) => r.id).join();
    const asc = table({ rows: frozen, defaultSort: { key: 'name', direction: 'ascending' } });
    expect(order(asc)).toEqual(['a', 'b', '', '']);
    const desc = table({ rows: frozen, defaultSort: { key: 'name', direction: 'descending' } });
    expect(order(desc)).toEqual(['b', 'a', '', '']);
    expect(frozen.map((r) => r.id).join(), 'the caller\'s array keeps its order').toBe(before);
    expect(flat('DataTable')).toContain('A `null` or `undefined` value sorts last in BOTH directions');
    expect(flat('DataTable')).toContain('sorted COPY of `rows`');
  });

  it('a click sorts ascending, then descending, then ascending; only the active header has aria-sort', async () => {
    const user = userEvent.setup();
    const onSortChange = vi.fn();
    const c = table({ onSortChange });
    const headers = (): (string | null)[] => [...c.querySelectorAll('th')].map((th) => th.getAttribute('aria-sort'));
    expect(headers()).toEqual([null, null]);
    const button = screen.getByRole('button', { name: /Name/ });
    await user.click(button);
    expect(headers()).toEqual(['ascending', null]);
    await user.click(button);
    expect(headers()).toEqual(['descending', null]);
    await user.click(button);
    expect(headers()).toEqual(['ascending', null]);
    expect(onSortChange.mock.calls.map((a) => (a[0] as { direction: string }).direction)).toEqual(['ascending', 'descending', 'ascending']);
    expect(flat('DataTable')).toContain('carries `aria-sort`');
  });

  it('an empty table has one cell that spans every column, and a sort that names no sortable column orders nothing', () => {
    const empty = table({ rows: [], empty: 'None yet' });
    const td = empty.querySelector('tbody td');
    expect(td?.getAttribute('colspan')).toBe('2');
    expect(td?.textContent).toBe('None yet');
    const unknown = table({ sort: { key: 'missing', direction: 'descending' } });
    expect(order(unknown)).toEqual(['b', '', 'a', '']);
    expect(unknown.querySelector('[aria-sort]')).toBeNull();
    expect(flat('DataTable')).toContain('orders nothing and marks nothing');
  });
});

describe('README: Tabs', () => {
  const tabs = [
    { value: 'a', label: 'A', panel: 'panel a' },
    { value: 'b', label: 'B', panel: 'panel b', disabled: true },
    { value: 'c', label: 'C', panel: 'panel c' },
  ];

  it('a value that names no enabled tab shows the first, and a click on that tab still calls onValueChange', async () => {
    const user = userEvent.setup();
    const onValueChange = vi.fn();
    render(<Tabs aria-label="T" tabs={tabs} value="nope" onValueChange={onValueChange} />);
    const first = screen.getByRole('tab', { name: 'A' });
    expect(first.getAttribute('aria-selected')).toBe('true');
    await user.click(first);
    expect(onValueChange).toHaveBeenCalledExactlyOnceWith('a');
    expect(flat('Tabs')).toContain('a click on that tab still calls `onValueChange`');
  });

  it('the arrows skip a disabled tab and wrap; manual activation selects only on Enter, Space or a click', async () => {
    const user = userEvent.setup();
    const onValueChange = vi.fn();
    render(<Tabs aria-label="T" tabs={tabs} onValueChange={onValueChange} />);
    screen.getByRole('tab', { name: 'A' }).focus();
    await user.keyboard('{ArrowRight}');
    expect(document.activeElement).toBe(screen.getByRole('tab', { name: 'C' }));
    expect(onValueChange).toHaveBeenLastCalledWith('c');
    await user.keyboard('{ArrowRight}');
    expect(document.activeElement).toBe(screen.getByRole('tab', { name: 'A' }));
    const text = flat('Tabs');
    expect(text).toContain('moves focus to the next or previous ENABLED tab and wraps');
    const calls = onValueChange.mock.calls.length;
    render(<Tabs aria-label="M" activation="manual" tabs={tabs} onValueChange={onValueChange} />);
    const manual = screen.getAllByRole('tab', { name: 'A' })[1];
    manual?.focus();
    await user.keyboard('{ArrowRight}');
    expect(onValueChange.mock.calls.length, 'an arrow in manual mode does not select').toBe(calls);
    await user.keyboard('{Enter}');
    expect(onValueChange).toHaveBeenLastCalledWith('c');
    expect(text).toContain('`manual` selects only on Enter, Space or a click');
  });

  it('every panel is rendered, the unselected ones hidden, and the selected panel has tabIndex 0; role is dropped from a cast but onChange is not', () => {
    const onChange = vi.fn();
    const withInput = [{ value: 'a', label: <input aria-label="in" />, panel: 'panel a' }, ...tabs.slice(1)];
    const { container } = render(<Tabs aria-label="T" tabs={withInput} {...({ role: 'group', onChange } as object)} />);
    fireEvent.change(screen.getByLabelText('in'), { target: { value: 'z' } });
    expect(onChange, 'a cast onChange lands on the tablist: a change inside it reaches the spy').toHaveBeenCalledTimes(1);
    const panels = [...container.querySelectorAll('[role="tabpanel"]')];
    expect(panels.map((p) => (p as HTMLElement).hidden)).toEqual([false, true, true]);
    expect(panels[0]?.getAttribute('tabindex')).toBe('0');
    expect(container.querySelector('[role="tablist"]')).not.toBeNull();
    expect(container.querySelector('[role="group"]')).toBeNull();
    const text = flat('Tabs');
    expect(text).toContain('EVERY panel is rendered');
    expect(text).toContain('`children` and `onChange` are refused by the type only (a cast `onChange` lands on the tablist');
  });

  it('a switch between controlled and uncontrolled is reported once per direction', () => {
    const err = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    try {
      const { rerender } = render(<Tabs aria-label="T" tabs={tabs} value="c" onValueChange={() => undefined} />);
      rerender(<Tabs aria-label="T" tabs={tabs} />);
      rerender(<Tabs aria-label="T" tabs={tabs} />);
      expect(err).toHaveBeenCalledTimes(1);
      expect(screen.getByRole('tab', { name: 'C' }).getAttribute('aria-selected'), 'the last controlled value stays').toBe('true');
      rerender(<Tabs aria-label="T" tabs={tabs} value="a" onValueChange={() => undefined} />);
      expect(err).toHaveBeenCalledTimes(2);
    } finally {
      err.mockRestore();
    }
    const text = flat('Tabs');
    expect(text).toContain('reported once per direction in development');
    expect(text).toContain('keeps the last controlled value as the selection');
  });
});

describe('README: Menu', () => {
  const setup = (extra: Partial<{ onSelect: () => void }> = {}) => {
    const onSelect = extra.onSelect ?? vi.fn();
    const off = vi.fn();
    const items = [
      { id: 'one', label: 'One', onSelect },
      { id: 'two', label: 'Two', onSelect: off, disabled: true },
    ];
    const view = render(<><Menu items={items}>Actions</Menu><button type="button">outside</button></>);
    return { onSelect, off, view, trigger: screen.getByRole('button', { name: 'Actions' }) };
  };

  it('Escape closes the menu and returns focus to the trigger', async () => {
    const user = userEvent.setup();
    const { trigger } = setup();
    await user.click(trigger);
    expect(screen.getByRole('menuitem', { name: 'One' })).toBe(document.activeElement);
    await user.keyboard('{Escape}');
    expect(screen.queryByRole('menu')).toBeNull();
    expect(document.activeElement).toBe(trigger);
    expect(flat('Menu')).toContain('Escape closes and focuses the trigger');
  });

  it('activating an item closes the menu, focuses the trigger, THEN calls onSelect; a disabled item is focusable and never activated', async () => {
    const user = userEvent.setup();
    let focusedWhenSelected: Element | null = null;
    const { trigger, off } = setup({ onSelect: () => { focusedWhenSelected = document.activeElement; } });
    await user.click(trigger);
    await user.keyboard('{ArrowDown}');
    const disabled = screen.getByRole('menuitem', { name: 'Two' });
    expect(document.activeElement).toBe(disabled);
    expect(disabled.getAttribute('aria-disabled')).toBe('true');
    await user.click(disabled);
    expect(off).not.toHaveBeenCalled();
    expect(screen.queryByRole('menu')).not.toBeNull();
    await user.click(screen.getByRole('menuitem', { name: 'One' }));
    expect(screen.queryByRole('menu')).toBeNull();
    expect(focusedWhenSelected).toBe(trigger);
    expect(flat('Menu')).toContain('closes the menu, focuses the trigger, THEN calls `onSelect`');
  });

  it('a pointerdown outside closes it and leaves focus where the press went; ArrowUp opens on the last item', async () => {
    const user = userEvent.setup();
    const { trigger } = setup();
    await user.click(trigger);
    await user.click(screen.getByRole('button', { name: 'outside' }));
    expect(screen.queryByRole('menu')).toBeNull();
    expect(document.activeElement).toBe(screen.getByRole('button', { name: 'outside' }));
    trigger.focus();
    await user.keyboard('{ArrowUp}');
    expect(document.activeElement).toBe(screen.getByRole('menuitem', { name: 'Two' }));
    const text = flat('Menu');
    expect(text).toContain('A `pointerdown` outside the menu and the trigger closes it and leaves focus where the press went');
    expect(text).toContain('ArrowUp on the last');
  });

  it('type, role and the aria-* the component owns are dropped from a cast', () => {
    const { container } = render(<Menu items={[]} {...({ type: 'submit', role: 'switch', 'aria-haspopup': 'dialog', 'aria-expanded': 'true', 'aria-controls': 'x', 'aria-owns': 'y', 'aria-activedescendant': 'z', dangerouslySetInnerHTML: { __html: '<i id="injected">x</i>' } } as object)}>Actions</Menu>);
    const trigger = container.querySelector('button');
    expect(trigger?.getAttribute('type')).toBe('button');
    expect(trigger?.hasAttribute('role')).toBe(false);
    expect(trigger?.getAttribute('aria-haspopup')).toBe('menu');
    expect(trigger?.getAttribute('aria-expanded')).toBe('false');
    expect(container.querySelector('#injected'), 'dangerouslySetInnerHTML is dropped at run time').toBeNull();
    expect(trigger?.textContent).toBe('Actions');
    for (const attr of ['aria-controls', 'aria-owns', 'aria-activedescendant']) expect(trigger?.hasAttribute(attr), attr).toBe(false);
  });
});
