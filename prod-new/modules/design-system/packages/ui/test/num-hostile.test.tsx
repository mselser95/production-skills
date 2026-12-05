// provenance: candidate; ttl: 2027-06-30; subject: Num keeps only id, title, lang, dir and lower-case data-* at run time (title not in compact notation), drops the raw-markup prop, aria-label, role, tabindex, style and upper-case keys without throwing, with one dev report per instance and none for undefined values
// These live outside src/ on purpose: the source guard refuses the raw-markup prop under src/, and a hostile caller needs it.
import { render } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { Num } from '../src/components/Num/Num.tsx';

afterEach(() => vi.restoreAllMocks());

const attrs = (el: Element): string[] => Array.from(el.attributes, (a) => `${a.name}=${a.value}`).sort();
const num = (props: Record<string, unknown>) => <Num {...({ value: 5, locale: 'en-US', ...props } as Parameters<typeof Num>[0])} />;

describe('Num refuses what a number element does not need', () => {
  it('drops raw markup, aria-label, role, tabindex, style and upper-case keys with an exact attribute list, never throwing', () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const hostile = {
      dangerouslySetInnerHTML: { __html: '<b>x</b>' },
      DANGEROUSLYSETINNERHTML: { __html: '<i>y</i>' },
      'aria-label': 'n',
      'ARIA-LABEL': 'n',
      role: 'button',
      tabIndex: 0,
      style: { margin: 0 },
      ID: 'big',
      Title: 'big',
      'data-Bad': '2',
      onClick: () => undefined,
    };
    const { container } = render(num(hostile));
    const el = container.firstElementChild;
    expect(attrs(el ?? container)).toEqual(['class=ds-num', 'value=5']);
    expect(el?.textContent).toBe('5');
    expect(el?.children.length).toBe(0);
    expect(spy).toHaveBeenCalledTimes(1);
    expect(String(spy.mock.calls[0]?.[0])).toMatch(/^Num: unsupported props dropped \(dangerouslySetInnerHTML, DANGEROUSLYSETINNERHTML, aria-label, ARIA-LABEL, role, tabIndex, style, ID, Title, data-Bad, onClick\)$/);
  });

  it('the fallback shape drops them too, and reports the format problem and the drops in one message', () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const { container } = render(num({ value: Number.NaN, dangerouslySetInnerHTML: { __html: '<b>x</b>' }, 'aria-label': 'n' }));
    const el = container.firstElementChild;
    expect(attrs(el ?? container)).toEqual(['class=ds-num', 'data-raw=NaN']);
    expect(el?.textContent).toBe('–');
    expect(spy).toHaveBeenCalledTimes(1);
    expect(String(spy.mock.calls[0]?.[0])).toBe('Num: value must be a finite number or a bigint (got NaN); an en dash is shown; unsupported props dropped (dangerouslySetInnerHTML, aria-label)');
  });

  it('keeps id, title, lang, dir and lower-case data-*, ignores undefined values, and reports nothing', () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const { container } = render(num({ id: 'n', title: 't', lang: 'de', dir: 'rtl', 'data-ok': '1', role: undefined, 'aria-label': undefined, style: undefined }));
    expect(attrs(container.firstElementChild ?? container)).toEqual(['class=ds-num', 'data-ok=1', 'dir=rtl', 'id=n', 'lang=de', 'title=t', 'value=5']);
    expect(spy).not.toHaveBeenCalled();
  });

  it('in compact notation a caller title is not accepted: the full number is the title, and nothing else changes', () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const { container } = render(num({ value: 1200, notation: 'compact', title: 'mine', id: 'n' }));
    expect(attrs(container.firstElementChild ?? container)).toEqual(['class=ds-num', 'id=n', 'title=1,200', 'value=1200']);
    expect(spy).toHaveBeenCalledTimes(1);
  });

  it('reports once per instance across re-renders', () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const { rerender } = render(num({ role: 'button' }));
    rerender(num({ role: 'link' }));
    expect(spy).toHaveBeenCalledTimes(1);
  });
});

describe('Num reserves what it writes itself, and keeps title a string', () => {
  it('a caller data-raw is dropped and reported, so it cannot pose as the fallback marker', () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const { container } = render(num({ 'data-raw': 'spoof', 'data-ok': '1' }));
    expect(attrs(container.firstElementChild ?? container)).toEqual(['class=ds-num', 'data-ok=1', 'value=5']);
    expect(spy).toHaveBeenCalledTimes(1);
    expect(String(spy.mock.calls[0]?.[0])).toContain('data-raw');
  });

  it('on the fallback the marker is the raw value, not the caller\'s', () => {
    vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const { container } = render(num({ value: Number.NaN, 'data-raw': 'spoof' }));
    expect(container.firstElementChild?.getAttribute('data-raw')).toBe('NaN');
  });

  it('a non-string title is dropped and reported on both paths', () => {
    for (const value of [5, Number.NaN]) {
      const spy = vi.spyOn(console, 'error').mockImplementation(() => undefined);
      const { container } = render(num({ value, title: { a: 1 } }));
      expect(container.firstElementChild?.hasAttribute('title'), String(value)).toBe(false);
      expect(String(spy.mock.calls[0]?.[0]), String(value)).toContain('title dropped (it must be a string)');
      spy.mockRestore();
    }
  });

  it('compact plus an unformattable value words the report for the en dash, which carries no title', () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const { container } = render(num({ value: Number.NaN, notation: 'compact', title: 'mine' }));
    expect(container.firstElementChild?.hasAttribute('title')).toBe(false);
    const msg = String(spy.mock.calls[0]?.[0]);
    expect(msg).toContain('the en dash carries no title');
    expect(msg).not.toContain('the element carries the full number');
  });
});
