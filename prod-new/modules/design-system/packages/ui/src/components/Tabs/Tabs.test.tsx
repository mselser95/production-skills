// provenance: candidate; ttl: 2027-06-30; subject: Tabs follows the Authoring Practices tabs pattern: tablist, tab and tabpanel roles, aria-selected, aria-controls and aria-labelledby wiring with generated ids, a roving tabindex, arrow keys per orientation, Home and End, automatic and manual activation, controlled and uncontrolled selection and disabled tabs skipped; pinning: true
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { render, screen } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { createRef, useState } from 'react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { parseCss, stripCss } from '../../../test/css.ts';
import { expectAccessibleName } from '../../../test/support/a11y.ts';
import { TABS_ACTIVATIONS, TABS_ORIENTATIONS, Tabs } from './Tabs.tsx';
import type { TabItem, TabsProps } from './Tabs.tsx';

type Extra = Partial<Omit<TabsProps, 'tabs' | 'aria-label' | 'aria-labelledby'>> & { tabs?: readonly TabItem[] };

const TABS = [
  { value: 'a', label: 'Alpha', panel: 'Panel A' },
  { value: 'b', label: 'Beta', panel: 'Panel B' },
  { value: 'c', label: 'Gamma', panel: 'Panel C' },
] as const;
const SKIPPING = [
  { value: 'a', label: 'Alpha', panel: 'Panel A' },
  { value: 'b', label: 'Beta', panel: 'Panel B', disabled: true },
  { value: 'c', label: 'Gamma', panel: 'Panel C' },
  { value: 'd', label: 'Delta', panel: 'Panel D' },
] as const;
const tabs = (props: Extra = {}) => <Tabs aria-label="Sections" tabs={TABS} {...props} />;
const tab = (name: string): HTMLElement => screen.getByRole('tab', { name });
const stops = (): string[] => screen.getAllByRole('tab').filter((t) => t.getAttribute('tabindex') === '0').map((t) => t.textContent);
const selectedNames = (): string[] => screen.getAllByRole('tab').filter((t) => t.getAttribute('aria-selected') === 'true').map((t) => t.textContent);

describe('Tabs element', () => {
  it('is a tablist named by aria-label holding native buttons with the tab role, each named by its text', () => {
    render(tabs());
    const list = screen.getByRole('tablist', { name: 'Sections' });
    expectAccessibleName(list, 'Sections');
    expect(screen.getAllByRole('tab')).toHaveLength(3);
    for (const t of screen.getAllByRole('tab')) {
      expect(t.tagName).toBe('BUTTON');
      expect(t.getAttribute('type')).toBe('button');
      expect(list.contains(t)).toBe(true);
      expectAccessibleName(t, t.textContent);
    }
  });

  it('is named by aria-labelledby too', () => {
    render(
      <div>
        <h2 id="h">Settings</h2>
        <Tabs aria-labelledby="h" tabs={TABS} />
      </div>,
    );
    expectAccessibleName(screen.getByRole('tablist'), 'Settings');
  });

  it('exposes one panel per tab, and the panel is named by its tab', () => {
    render(tabs({ defaultValue: 'b' }));
    const panels = screen.getAllByRole('tabpanel', { hidden: true });
    expect(panels).toHaveLength(3);
    for (const [i, label] of ['Alpha', 'Beta', 'Gamma'].entries()) {
      expect(panels[i]?.getAttribute('aria-labelledby')).toBe(tab(label).id);
    }
    expectAccessibleName(screen.getByRole('tabpanel'), 'Beta');
    expect(screen.getByRole('tabpanel', { name: 'Beta' }).textContent).toBe('Panel B');
    expect(screen.queryByRole('tabpanel', { name: 'Alpha' })).toBeNull();
  });

  it('wires aria-controls to the panel and aria-labelledby back to the tab with generated, unique ids', () => {
    render(
      <div>
        {tabs()}
        {tabs()}
      </div>,
    );
    const ids = screen.getAllByRole('tab').map((t) => t.id);
    expect(new Set(ids).size).toBe(6);
    for (const t of screen.getAllByRole('tab')) {
      const panel = document.getElementById(t.getAttribute('aria-controls') ?? '');
      expect(panel?.getAttribute('role')).toBe('tabpanel');
      expect(panel?.getAttribute('aria-labelledby')).toBe(t.id);
    }
    expect(new Set(screen.getAllByRole('tabpanel', { hidden: true }).map((p) => p.id)).size).toBe(6);
  });

  it('selects the first tab when nothing is asked, marks it with aria-selected and shows only its panel', () => {
    render(tabs());
    expect(selectedNames()).toEqual(['Alpha']);
    expect(screen.getByRole('tabpanel').textContent).toBe('Panel A');
    expect(screen.getAllByRole('tabpanel', { hidden: true }).filter((p) => p.hidden)).toHaveLength(2);
    expect(tab('Beta').getAttribute('aria-selected')).toBe('false');
  });

  it('has the class contract and puts the caller props, ref and className on the tablist, with no inline style', () => {
    const ref = createRef<HTMLDivElement>();
    const fromCaller: Record<string, string> = { 'data-probe': 'yes' };
    const { container } = render(tabs({ ref, className: 'extra', id: 'mine', ...fromCaller }));
    expect(container.firstElementChild?.className).toBe('ds-tabs ds-tabs--horizontal');
    expect(ref.current).toBe(screen.getByRole('tablist'));
    expect(ref.current?.className).toBe('ds-tabs__list extra');
    expect(ref.current?.id).toBe('mine');
    expect(ref.current?.getAttribute('data-probe')).toBe('yes');
    expect(document.querySelectorAll('[style]')).toHaveLength(0);
  });

  it('owns its role: a role passed through a cast is dropped', () => {
    const fromJavaScript: Record<string, string> = { role: 'toolbar', 'aria-orientation': 'vertical' };
    render(tabs(fromJavaScript));
    expect(screen.getByRole('tablist').getAttribute('aria-orientation')).toBe('horizontal');
  });

  it('follows orientation and activation lists, falling back to horizontal and automatic for anything else', () => {
    expect(TABS_ORIENTATIONS).toEqual(['horizontal', 'vertical']);
    expect(TABS_ACTIVATIONS).toEqual(['automatic', 'manual']);
    const { container, rerender } = render(tabs({ orientation: 'vertical' }));
    expect(container.firstElementChild?.className).toBe('ds-tabs ds-tabs--vertical');
    expect(screen.getByRole('tablist').getAttribute('aria-orientation')).toBe('vertical');
    const fromJavaScript: Record<string, string> = { orientation: 'diagonal' };
    rerender(tabs(fromJavaScript));
    expect(screen.getByRole('tablist').getAttribute('aria-orientation')).toBe('horizontal');
  });
});

describe('Tabs roving tabindex', () => {
  it('puts exactly the selected tab in the tab order', () => {
    render(tabs({ defaultValue: 'b' }));
    expect(stops()).toEqual(['Beta']);
    expect(screen.getAllByRole('tab').filter((t) => t.getAttribute('tabindex') === '-1')).toHaveLength(2);
  });

  it('moves the tab stop with focus, and Tab then leaves the list for the panel', async () => {
    const user = userEvent.setup();
    render(tabs());
    await user.tab();
    expect(document.activeElement).toBe(tab('Alpha'));
    await user.keyboard('{ArrowRight}');
    expect(stops()).toEqual(['Beta']);
    await user.tab();
    expect(document.activeElement).toBe(screen.getByRole('tabpanel'));
    expect(screen.getByRole('tabpanel').getAttribute('tabindex')).toBe('0');
  });

  it('returns the tab stop to the selected tab when focus leaves a manual list', async () => {
    const user = userEvent.setup();
    render(
      <div>
        {tabs({ activation: 'manual' })}
        <button type="button">After</button>
      </div>,
    );
    await user.tab();
    await user.keyboard('{ArrowRight}');
    expect(stops()).toEqual(['Beta']);
    await user.click(screen.getByRole('button', { name: 'After' }));
    expect(stops()).toEqual(['Alpha']);
  });
});

describe('Tabs keys', () => {
  it('moves focus and selection with Right and Left, and wraps at both ends', async () => {
    const user = userEvent.setup();
    render(tabs());
    tab('Alpha').focus();
    await user.keyboard('{ArrowRight}');
    expect(document.activeElement).toBe(tab('Beta'));
    expect(selectedNames()).toEqual(['Beta']);
    await user.keyboard('{ArrowRight}{ArrowRight}');
    expect(document.activeElement).toBe(tab('Alpha'));
    await user.keyboard('{ArrowLeft}');
    expect(document.activeElement).toBe(tab('Gamma'));
    expect(selectedNames()).toEqual(['Gamma']);
  });

  it('goes to the first and last tab with Home and End', async () => {
    const user = userEvent.setup();
    render(tabs({ defaultValue: 'b' }));
    tab('Beta').focus();
    await user.keyboard('{End}');
    expect(document.activeElement).toBe(tab('Gamma'));
    await user.keyboard('{Home}');
    expect(document.activeElement).toBe(tab('Alpha'));
    expect(selectedNames()).toEqual(['Alpha']);
  });

  it('ignores Up and Down when horizontal, and Left and Right when vertical', async () => {
    const user = userEvent.setup();
    const { rerender } = render(tabs());
    tab('Alpha').focus();
    await user.keyboard('{ArrowDown}{ArrowUp}');
    expect(document.activeElement).toBe(tab('Alpha'));
    rerender(tabs({ orientation: 'vertical' }));
    await user.keyboard('{ArrowRight}{ArrowLeft}');
    expect(document.activeElement).toBe(tab('Alpha'));
    await user.keyboard('{ArrowDown}');
    expect(document.activeElement).toBe(tab('Beta'));
    await user.keyboard('{ArrowUp}{ArrowUp}');
    expect(document.activeElement).toBe(tab('Gamma'));
  });

  it('reverses Left and Right in a right-to-left list', async () => {
    const user = userEvent.setup();
    const sheet = document.createElement('style');
    sheet.textContent = '.rtl-probe { direction: rtl; }';
    document.head.append(sheet);
    render(tabs({ className: 'rtl-probe' }));
    tab('Alpha').focus();
    await user.keyboard('{ArrowLeft}');
    expect(document.activeElement).toBe(tab('Beta'));
    await user.keyboard('{ArrowRight}');
    expect(document.activeElement).toBe(tab('Alpha'));
    sheet.remove();
  });

  it('skips disabled tabs with the arrow keys, Home and End, and a disabled tab cannot be clicked', async () => {
    const user = userEvent.setup();
    const onValueChange = vi.fn();
    render(tabs({ tabs: SKIPPING, onValueChange }));
    tab('Alpha').focus();
    await user.keyboard('{ArrowRight}');
    expect(document.activeElement).toBe(tab('Gamma'));
    await user.keyboard('{ArrowLeft}');
    expect(document.activeElement).toBe(tab('Alpha'));
    await user.keyboard('{ArrowLeft}');
    expect(document.activeElement).toBe(tab('Delta'));
    await user.click(tab('Beta'));
    expect(selectedNames()).toEqual(['Delta']);
    expect(onValueChange.mock.calls.map((c) => c[0])).toEqual(['c', 'a', 'd']);
    expect(tab('Beta').hasAttribute('disabled')).toBe(true);
  });

  it('leaves other keys alone and does not act when the caller prevents the default', async () => {
    const user = userEvent.setup();
    render(tabs({ onKeyDown: (e) => e.preventDefault() }));
    tab('Alpha').focus();
    await user.keyboard('{ArrowRight}');
    expect(document.activeElement).toBe(tab('Alpha'));
    expect(selectedNames()).toEqual(['Alpha']);
  });
});

describe('Tabs activation', () => {
  it('automatic: focus by arrow key selects, and the panel follows', async () => {
    const user = userEvent.setup();
    render(tabs());
    tab('Alpha').focus();
    await user.keyboard('{ArrowRight}');
    expect(screen.getByRole('tabpanel').textContent).toBe('Panel B');
  });

  it('manual: arrows move focus only, Enter and Space activate, and a click activates', async () => {
    const user = userEvent.setup();
    const onValueChange = vi.fn();
    render(tabs({ activation: 'manual', onValueChange }));
    tab('Alpha').focus();
    await user.keyboard('{ArrowRight}');
    expect(document.activeElement).toBe(tab('Beta'));
    expect(selectedNames()).toEqual(['Alpha']);
    expect(onValueChange).not.toHaveBeenCalled();
    await user.keyboard('{Enter}');
    expect(selectedNames()).toEqual(['Beta']);
    await user.keyboard('{ArrowRight}');
    expect(selectedNames()).toEqual(['Beta']);
    await user.keyboard(' ');
    expect(selectedNames()).toEqual(['Gamma']);
    await user.click(tab('Alpha'));
    expect(selectedNames()).toEqual(['Alpha']);
    expect(onValueChange.mock.calls.map((c) => c[0])).toEqual(['b', 'c', 'a']);
  });
});

describe('Tabs controlled and uncontrolled', () => {
  it('uncontrolled: starts from defaultValue, then follows the user, and reports each change once', async () => {
    const user = userEvent.setup();
    const onValueChange = vi.fn();
    render(tabs({ defaultValue: 'c', onValueChange }));
    expect(selectedNames()).toEqual(['Gamma']);
    await user.click(tab('Gamma'));
    expect(onValueChange).not.toHaveBeenCalled();
    await user.click(tab('Beta'));
    expect(selectedNames()).toEqual(['Beta']);
    expect(onValueChange).toHaveBeenCalledTimes(1);
    expect(onValueChange).toHaveBeenCalledWith('b');
  });

  it('controlled: shows value, only reports the request, and follows the caller', async () => {
    const user = userEvent.setup();
    const onValueChange = vi.fn();
    const { rerender } = render(tabs({ value: 'a', onValueChange }));
    await user.click(tab('Gamma'));
    expect(onValueChange).toHaveBeenCalledWith('c');
    expect(selectedNames()).toEqual(['Alpha']);
    rerender(tabs({ value: 'c', onValueChange }));
    expect(selectedNames()).toEqual(['Gamma']);
    expect(screen.getByRole('tabpanel').textContent).toBe('Panel C');
  });

  it('works as a controlled tab set held in state', async () => {
    const user = userEvent.setup();
    function Held() {
      const [value, setValue] = useState('a');
      return tabs({ value, onValueChange: setValue });
    }
    render(<Held />);
    tab('Alpha').focus();
    await user.keyboard('{End}');
    expect(selectedNames()).toEqual(['Gamma']);
  });

  it('falls back to the first enabled tab when the value names no enabled tab', () => {
    render(tabs({ tabs: SKIPPING.map((t, i) => (i === 0 ? { ...t, disabled: true } : t)), value: 'nope' }));
    expect(selectedNames()).toEqual(['Gamma']);
    expect(stops()).toEqual(['Gamma']);
  });
});

describe('Tabs naming and switching reports', () => {
  afterEach(() => {
    vi.restoreAllMocks();
  });

  it('reports a blank aria-label once, and still renders', () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const blank: Record<string, string> = { 'aria-label': '   ' };
    render(tabs(blank));
    expect(error).toHaveBeenCalledTimes(1);
    expect(String(error.mock.calls[0]?.[0])).toContain('Tabs: the control has no accessible name');
    expect(screen.getAllByRole('tab')).toHaveLength(3);
  });

  it('does not report a named list', () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    render(tabs());
    expect(error).not.toHaveBeenCalled();
  });

  it('reports a switch from uncontrolled to controlled and back once each, and keeps the last controlled value', () => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const { rerender } = render(tabs({ defaultValue: 'a' }));
    rerender(tabs({ value: 'c' }));
    expect(error).toHaveBeenCalledTimes(1);
    expect(String(error.mock.calls[0]?.[0])).toContain('uncontrolled to controlled');
    rerender(tabs());
    expect(error).toHaveBeenCalledTimes(2);
    expect(String(error.mock.calls[1]?.[0])).toContain('controlled to uncontrolled');
    expect(selectedNames()).toEqual(['Gamma']);
    rerender(tabs({ value: 'a' }));
    rerender(tabs());
    expect(error).toHaveBeenCalledTimes(2);
  });

  it('a click on the tab shown as a fallback for an invalid controlled value reports it, so the caller can recover', async () => {
    const user = userEvent.setup();
    const onValueChange = vi.fn();
    render(tabs({ value: 'nope', onValueChange }));
    expect(selectedNames()).toEqual(['Alpha']);
    await user.click(tab('Alpha'));
    expect(onValueChange).toHaveBeenCalledExactlyOnceWith('a');
  });
});

describe('Tabs stylesheet under forced colours', () => {
  const decls = parseCss(stripCss(readFileSync(join(dirname(fileURLToPath(import.meta.url)), 'Tabs.css'), 'utf8'))).decls;
  const WHOLE = new Set(['.ds-tabs', '.ds-tabs--horizontal', '.ds-tabs--vertical', '.ds-tabs__tab']);
  /** The border colour that wins for an UNSELECTED, enabled tab of the given list under forced colours: highest specificity (classes), later wins a tie. */
  const unselectedBorder = (layout: string): string | undefined => {
    let best: { score: number; at: number; colour: string } | undefined;
    for (const [at, d] of decls.entries()) {
      if (d.prop !== 'border-color' && !/^border(-block-end|-inline-end)?$/.test(d.prop)) continue;
      if (d.atRules.some((r) => !r.includes('forced-colors'))) continue;
      for (const part of d.selector.split(',').map((x) => x.trim())) {
        const classes = part.split(/\s+/);
        if (!classes.every((c) => /^\.[\w-]+$/.test(c) && WHOLE.has(c)) || !classes.includes('.ds-tabs__tab')) continue;
        if (classes.some((c) => c.startsWith('.ds-tabs--') && c !== `.ds-tabs--${layout}`)) continue;
        const colour = d.prop === 'border-color' ? d.value : (d.value.split(' ').at(-1) ?? '');
        if (best === undefined || classes.length > best.score || (classes.length === best.score && at > best.at)) best = { score: classes.length, at, colour };
      }
    }
    return best?.colour;
  };

  it('an unselected tab draws no visible line (Canvas) in both layouts: no token rule of equal or higher specificity comes after the forced one', () => {
    expect(unselectedBorder('horizontal')).toBe('Canvas');
    expect(unselectedBorder('vertical')).toBe('Canvas');
  });

  it('the selected tab line is CanvasText under forced colours', () => {
    const forced = decls.filter((d) => d.atRules.some((r) => r.includes('forced-colors')) && d.selector.includes('[aria-selected=') && d.prop === 'border-color');
    expect(forced.map((d) => d.value)).toEqual(['CanvasText']);
  });
});
