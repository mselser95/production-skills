// provenance: candidate; ttl: 2027-06-30; subject: Num is a <data> element whose value attribute is the machine value and whose text is Intl.NumberFormat output; invalid input renders an en dash, never throws, and is reported once
import { render } from '@testing-library/react';
import { StrictMode, createRef } from 'react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { NUM_NOTATIONS, NUM_SIGN_DISPLAYS, NUM_FORMATS, Num } from './Num.tsx';

afterEach(() => {
  vi.restoreAllMocks();
  vi.unstubAllEnvs();
});

const numOf = (container: HTMLElement): HTMLElement => {
  const el = container.firstElementChild;
  if (!(el instanceof HTMLElement)) throw new Error('nothing rendered');
  return el;
};

describe('Num formatting', () => {
  it('renders a <data> whose text is the number formatted for the locale, in two locales', () => {
    const en = render(<Num value={1234567.891} locale="en-US" />);
    expect(numOf(en.container).tagName).toBe('DATA');
    expect(numOf(en.container).textContent).toBe('1,234,567.891');
    const de = render(<Num value={1234567.891} locale="de-DE" />);
    expect(numOf(de.container).textContent).toBe('1.234.567,891');
  });

  it('formats currency and percent', () => {
    const eur = render(<Num value={1234.5} locale="de-DE" format="currency" currency="EUR" />);
    expect(numOf(eur.container).textContent).toBe('1.234,50 €');
    const usd = render(<Num value={1234.5} locale="en-US" format="currency" currency="USD" />);
    expect(numOf(usd.container).textContent).toBe('$1,234.50');
    const pct = render(<Num value={0.256} locale="en-US" format="percent" maximumFractionDigits={1} />);
    expect(numOf(pct.container).textContent).toBe('25.6%');
  });

  it('formats a unit, a sign and fraction digits', () => {
    const unit = render(<Num value={12} locale="en-US" format="unit" unit="kilometer" />);
    expect(numOf(unit.container).textContent).toBe('12 km');
    const sign = render(<Num value={5} locale="en-US" signDisplay="always" minimumFractionDigits={2} />);
    expect(numOf(sign.container).textContent).toBe('+5.00');
  });

  it('formats a bigint exactly and writes it as the value attribute', () => {
    const { container } = render(<Num value={12345678901234567890n} locale="en-US" />);
    expect(numOf(container).textContent).toBe('12,345,678,901,234,567,890');
    expect(numOf(container).getAttribute('value')).toBe('12345678901234567890');
  });
});

describe('Num machine value, title and element', () => {
  it('the value attribute is String(value), whatever the locale and style', () => {
    const { container } = render(<Num value={0.256} locale="de-DE" format="percent" />);
    expect(numOf(container).getAttribute('value')).toBe('0.256');
    expect(numOf(container).textContent).toBe('26 %');
  });

  it('compact notation shortens the text and keeps the full standard-notation number in the title', () => {
    const { container } = render(<Num value={1234567} locale="en-US" notation="compact" />);
    expect(numOf(container).textContent).toBe('1.2M');
    expect(numOf(container).getAttribute('title')).toBe('1,234,567');
  });

  it('standard notation writes no title of its own; a caller title passes through', () => {
    const plain = render(<Num value={5} locale="en-US" />);
    expect(numOf(plain.container).hasAttribute('title')).toBe(false);
    const own = render(<Num value={5} locale="en-US" title="Hint" />);
    expect(numOf(own.container).getAttribute('title')).toBe('Hint');
  });

  it('compact notation does not accept a caller title: Num writes its own, and says so once', () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const { container } = render(<Num value={1200} locale="en-US" notation="compact" title="Hint" />);
    expect(numOf(container).getAttribute('title')).toBe('1,200');
    expect(spy).toHaveBeenCalledTimes(1);
    expect(String(spy.mock.calls[0]?.[0])).toBe('Num: title ignored in compact notation (the element carries the full number)');
  });

  it('writes no aria-label: the text is the accessible content', () => {
    const { container } = render(<Num value={5} locale="en-US" notation="compact" />);
    expect(numOf(container).hasAttribute('aria-label')).toBe(false);
  });

  it('forwards ref, class and native attributes; children are not accepted at run time', () => {
    vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const ref = createRef<HTMLDataElement>();
    const stray: Record<string, string> = { children: 'ignored' };
    const { container } = render(<Num ref={ref} value={7} locale="en-US" id="n1" className="extra" data-probe="yes" {...stray} />);
    expect(ref.current).toBe(numOf(container));
    expect(numOf(container).className).toBe('ds-num extra');
    expect(numOf(container).getAttribute('id')).toBe('n1');
    expect(numOf(container).getAttribute('data-probe')).toBe('yes');
    expect(numOf(container).textContent).toBe('7');
  });

  it('exports its lists', () => {
    expect(NUM_FORMATS).toEqual(['decimal', 'percent', 'currency', 'unit']);
    expect(NUM_NOTATIONS).toEqual(['standard', 'compact']);
    expect(NUM_SIGN_DISPLAYS).toContain('exceptZero');
  });
});

/** What a plain-JS caller can pass: values the types refuse. */
const loose = (o: Record<string, string>): Record<string, string> => o;

describe('Num never throws on invalid input', () => {
  const cases: ReadonlyArray<readonly [string, () => React.ReactElement, string]> = [
    ['NaN', () => <Num value={Number.NaN} />, 'NaN'],
    ['Infinity', () => <Num value={Number.POSITIVE_INFINITY} />, 'Infinity'],
    ['-Infinity', () => <Num value={Number.NEGATIVE_INFINITY} />, '-Infinity'],
    ['minimumFractionDigits above maximumFractionDigits', () => <Num value={5} locale="en-US" minimumFractionDigits={5} maximumFractionDigits={2} />, '5'],
    ['a bad locale', () => <Num value={5} locale="en_US" />, '5'],
    ['an invalid format at run time', () => <Num value={5} {...loose({ format: 'bogus' })} />, '5'],
    ['an invalid signDisplay at run time', () => <Num value={5} {...loose({ signDisplay: 'bogus' })} />, '5'],
    ['an invalid notation at run time', () => <Num value={5} {...loose({ notation: 'bogus' })} />, '5'],
    ['a string value at run time', () => <Num value={5} {...loose({ value: '5' })} />, '5'],
  ];
  for (const [name, element, raw] of cases) {
    it(`${name}: an en dash, the raw value in data-raw, no value attribute, reported once across re-renders`, () => {
      const spy = vi.spyOn(console, 'error').mockImplementation(() => undefined);
      const { container, rerender } = render(element());
      rerender(element());
      expect(numOf(container).textContent).toBe('–');
      expect(numOf(container).getAttribute('data-raw')).toBe(raw);
      expect(numOf(container).hasAttribute('value')).toBe(false);
      expect(spy).toHaveBeenCalledTimes(1);
      expect(String(spy.mock.calls[0]?.[0])).toMatch(/^Num: /);
    });
  }

  it('a finite value reports nothing', () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    render(<Num value={5} locale="en-US" />);
    expect(spy).not.toHaveBeenCalled();
  });
});

describe('Num compact title', () => {
  it('with currency, the title is the full currency amount', () => {
    const { container } = render(<Num value={1234567} locale="en-US" format="currency" currency="USD" notation="compact" />);
    expect(numOf(container).textContent).toBe('$1.2M');
    expect(numOf(container).getAttribute('title')).toBe('$1,234,567.00');
  });

  it('with a bigint, the title carries every digit', () => {
    const { container } = render(<Num value={12345678901234567890n} locale="en-US" notation="compact" />);
    expect(numOf(container).getAttribute('title')).toBe('12,345,678,901,234,567,890');
    expect(numOf(container).getAttribute('value')).toBe('12345678901234567890');
  });
});

describe('Num development report', () => {
  it('reports once per instance under StrictMode and not again on re-render', () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const { rerender } = render(<StrictMode><Num value={Number.NaN} /></StrictMode>);
    expect(spy).toHaveBeenCalledTimes(1);
    rerender(<StrictMode><Num value={Number.NaN} /></StrictMode>);
    expect(spy).toHaveBeenCalledTimes(1);
  });

  it('is silent in production and still renders the en dash', () => {
    vi.stubEnv('NODE_ENV', 'production');
    const spy = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const { container } = render(<Num value={Number.NaN} />);
    expect(numOf(container).textContent).toBe('–');
    expect(spy).not.toHaveBeenCalled();
    vi.unstubAllEnvs();
  });
});
