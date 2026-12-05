// provenance: candidate; ttl: 2027-06-30; subject: Divider is a static separator: an hr by default, a div with role separator and aria-orientation vertical when vertical, a role none div when decorative; only an allowlist of caller attributes reaches the DOM; an invalid orientation or spacing falls back and reports once
import { render } from '@testing-library/react';
import { createRef } from 'react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { Divider } from './Divider.tsx';

afterEach(() => vi.restoreAllMocks());

const divOf = (container: HTMLElement): HTMLElement => {
  const el = container.firstElementChild;
  if (!(el instanceof HTMLElement)) throw new Error('nothing rendered');
  return el;
};

/** The whole attribute set, sorted, so a test states exactly what is on the element. */
const attrs = (el: HTMLElement): string[] => Array.from(el.attributes, (a) => `${a.name}=${a.value}`).sort();

const diagonal: Record<string, unknown> = { orientation: 'diagonal' };
const huge: Record<string, unknown> = { spacing: 'huge' };
const hostile: Record<string, unknown> = {
  role: 'button', ROLE: 'button', 'aria-orientation': 'vertical', 'aria-hidden': true, 'aria-HIDDEN': 'true', 'aria-label': 'x', tabIndex: 0, tabindex: '0',
  contentEditable: true, onClick: () => {}, children: 'kids',
};

describe('Divider full attribute set per shape', () => {
  it('default is an hr with only its class', () => {
    const el = divOf(render(<Divider />).container);
    expect(el.tagName).toBe('HR');
    expect(attrs(el)).toEqual(['class=ds-divider ds-divider--horizontal ds-divider--spacing-none']);
  });

  it('vertical is a div with the separator role and aria-orientation', () => {
    const el = divOf(render(<Divider orientation="vertical" spacing="md" />).container);
    expect(el.tagName).toBe('DIV');
    expect(attrs(el)).toEqual(['aria-orientation=vertical', 'class=ds-divider ds-divider--vertical ds-divider--spacing-md', 'role=separator']);
  });

  it('decorative is a role none div, in both orientations, with nothing else', () => {
    for (const orientation of ['horizontal', 'vertical'] as const) {
      const el = divOf(render(<Divider decorative orientation={orientation} spacing="lg" />).container);
      expect(el.tagName).toBe('DIV');
      expect(attrs(el)).toEqual([`class=ds-divider ds-divider--${orientation} ds-divider--spacing-lg`, 'role=none']);
    }
  });

  it('keeps the allowlisted attributes and lower-case data-*', () => {
    const el = divOf(render(<Divider id="d" title="t" lang="en" dir="ltr" data-x="1" />).container);
    expect(attrs(el)).toEqual(['class=ds-divider ds-divider--horizontal ds-divider--spacing-none', 'data-x=1', 'dir=ltr', 'id=d', 'lang=en', 'title=t']);
  });
});

describe('Divider drops everything else, whatever the types said', () => {
  it('a hostile spread leaves each shape with exactly its own attributes', () => {
    vi.spyOn(console, 'error').mockImplementation(() => {});
    expect(attrs(divOf(render(<Divider {...hostile} />).container))).toEqual(['class=ds-divider ds-divider--horizontal ds-divider--spacing-none']);
    expect(attrs(divOf(render(<Divider orientation="vertical" {...hostile} />).container))).toEqual(['aria-orientation=vertical', 'class=ds-divider ds-divider--vertical ds-divider--spacing-none', 'role=separator']);
    const dec = divOf(render(<Divider decorative {...hostile} />).container);
    expect(attrs(dec)).toEqual(['class=ds-divider ds-divider--horizontal ds-divider--spacing-none', 'role=none']);
    expect(dec.childNodes.length).toBe(0);
  });

  it('case variants, an upper-case data prefix and a handler do not get through', () => {
    const spread: Record<string, unknown> = { ROLE: 'button', tabindex: '0', 'aria-HIDDEN': 'true', 'DATA-x': '1', onclick: () => {} };
    vi.spyOn(console, 'error').mockImplementation(() => {});
    const el = divOf(render(<Divider {...spread} />).container);
    expect(attrs(el)).toEqual(['class=ds-divider ds-divider--horizontal ds-divider--spacing-none']);
    el.focus();
    expect(document.activeElement).not.toBe(el);
  });

  it('contentEditable and children do not get through, and nothing is injected', () => {
    vi.spyOn(console, 'error').mockImplementation(() => {});
    const bad: Record<string, unknown> = { contentEditable: true, children: 'k' };
    const shapes: Record<string, unknown>[] = [{}, { orientation: 'vertical' }, { decorative: true }];
    for (const shape of shapes) {
      const el = divOf(render(<Divider {...shape} {...bad} />).container);
      expect(el.childNodes.length).toBe(0);
      expect(el.hasAttribute('contenteditable')).toBe(false);
    }
  });

  it('decorative plus aria-label carries no aria-*', () => {
    vi.spyOn(console, 'error').mockImplementation(() => {});
    const label: Record<string, unknown> = { 'aria-label': 'x', 'aria-labelledby': 'y' };
    expect(attrs(divOf(render(<Divider decorative {...label} />).container))).toEqual(['class=ds-divider ds-divider--horizontal ds-divider--spacing-none', 'role=none']);
  });

  it('decorative drops a title, a separator keeps it', () => {
    const base = 'class=ds-divider ds-divider--horizontal ds-divider--spacing-none';
    expect(attrs(divOf(render(<Divider decorative title="t" />).container))).toEqual([base, 'role=none']);
    expect(attrs(divOf(render(<Divider title="t" />).container))).toEqual([base, 'title=t']);
    expect(attrs(divOf(render(<Divider orientation="vertical" title="t" />).container))).toContain('title=t');
  });

  it('an undefined disallowed prop is not dropped and reports nothing; a defined one reports', () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => {});
    const undef: Record<string, unknown> = { 'aria-label': undefined, role: undefined, children: undefined, tabIndex: undefined };
    expect(attrs(divOf(render(<Divider {...undef} />).container))).toEqual(['class=ds-divider ds-divider--horizontal ds-divider--spacing-none']);
    expect(spy).not.toHaveBeenCalled();
    const defined: Record<string, unknown> = { 'aria-label': 'x' };
    render(<Divider {...defined} />);
    expect(spy).toHaveBeenCalledTimes(1);
    expect(String(spy.mock.calls[0]?.[0])).toContain('aria-label');
  });

  it('reports the dropped props once in development', () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => {});
    const { rerender } = render(<Divider {...hostile} />);
    rerender(<Divider {...hostile} className="again" />);
    expect(spy).toHaveBeenCalledTimes(1);
    expect(String(spy.mock.calls[0]?.[0])).toContain('children');
  });
});

describe('Divider fallbacks', () => {
  it('an invalid orientation falls back to horizontal and reports once', () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => {});
    const { rerender, container } = render(<Divider {...diagonal} />);
    expect(attrs(divOf(container))).toEqual(['class=ds-divider ds-divider--horizontal ds-divider--spacing-none']);
    rerender(<Divider {...diagonal} className="again" />);
    expect(spy).toHaveBeenCalledTimes(1);
    expect(String(spy.mock.calls[0]?.[0])).toContain('diagonal');
  });

  it('an invalid spacing falls back to none and reports once', () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => {});
    const { container } = render(<Divider {...huge} />);
    expect(divOf(container).className).toContain('ds-divider--spacing-none');
    expect(spy).toHaveBeenCalledTimes(1);
    expect(String(spy.mock.calls[0]?.[0])).toContain('huge');
  });

  it('valid or absent props report nothing', () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => {});
    render(<Divider orientation="vertical" spacing="md" />);
    render(<Divider />);
    expect(spy).not.toHaveBeenCalled();
  });
});

describe('Divider className and ref', () => {
  it('merges a caller class and forwards the ref', () => {
    const ref = createRef<HTMLHRElement>();
    const el = divOf(render(<Divider ref={ref} className="extra" />).container);
    expect(attrs(el)).toEqual(['class=ds-divider ds-divider--horizontal ds-divider--spacing-none extra']);
    expect(ref.current).toBe(el);
  });
});
