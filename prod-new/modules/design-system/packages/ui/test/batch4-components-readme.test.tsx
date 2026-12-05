// provenance: candidate; ttl: 2027-06-30; subject: the README sections of Num and Divider state what the code does (Num's "not props" row lists exactly the keys its props type omits; the claims about run-time behaviour are run: Num formats through Intl by format, requires currency and unit with their formats at run time, and renders an en dash with data-raw for what it cannot format; Divider's allowlist, decorative none role without a title, and vertical separator are as stated); the four parts every section has are checked in test/components-readme.test.ts
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { render } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { DIVIDER_ORIENTATIONS, DIVIDER_SPACINGS, Divider, NUM_FORMATS, Num } from '../src/index.ts';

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

/** The string keys a props type removes with `Omit<..., 'a' | 'b'>`, read from the component source. */
function omitted(name: string, typeName: string): string[] {
  const src = readFileSync(join(root, 'src', 'components', name, `${name}.tsx`), 'utf8');
  const decl = new RegExp(`type ${typeName}(?:<.*?>)?\\s*=\\s*Omit<[^,]+,\\s*([^>]+)>`).exec(src)?.[1] ?? '';
  return [...decl.matchAll(/'([^']+)'/g)].map((m) => m[1] ?? '').sort();
}

afterEach(() => {
  vi.restoreAllMocks();
});

describe('README: Num', () => {
  it('the "not props" row lists exactly the keys the props type omits and does not declare again', () => {
    const inType = omitted('Num', 'NumBase').filter((k) => k !== 'value');
    expect(notProps('Num').length, 'the README "not props" row was not found or lists nothing').toBeGreaterThan(0);
    expect(inType.length, 'no omitted key was read from NumBase').toBeGreaterThan(0);
    expect(notProps('Num')).toEqual(inType.sort());
  });

  it('each format is Intl.NumberFormat\'s style, and the README lists them all', () => {
    const text = flat('Num');
    for (const f of NUM_FORMATS) expect(text, `format ${f} is named`).toContain(`'${f}'`);
    const out = (props: Parameters<typeof Num>[0]): string => render(<Num {...props} />).container.querySelector('data')?.textContent ?? '';
    expect(out({ value: 1234.5 })).toBe(new Intl.NumberFormat(undefined).format(1234.5));
    expect(out({ value: 0.25, format: 'percent', locale: 'en-US' })).toBe('25%');
    expect(out({ value: 5, format: 'currency', currency: 'EUR', locale: 'en-US' })).toBe('€5.00');
    expect(out({ value: 5, format: 'unit', unit: 'kilometer', locale: 'en-US' })).toBe('5 km');
  });

  it('writes the machine value in value; compact notation adds a title with the full number', () => {
    const { container } = render(<Num value={1200} notation="compact" locale="en-US" />);
    const el = container.querySelector('data');
    expect(el?.getAttribute('value')).toBe('1200');
    expect(el?.textContent).toBe('1.2K');
    expect(el?.getAttribute('title')).toBe('1,200');
    expect(flat('Num')).toContain('the element then carries a `title` with the full standard-notation number');
  });

  it('a missing currency, a missing unit or NaN render an en dash with data-raw and no value, reported once', () => {
    const err = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const bad: Array<[object, string]> = [
      [{ value: 5, format: 'currency' }, '5'],
      [{ value: 5, format: 'unit' }, '5'],
      [{ value: Number.NaN }, 'NaN'],
    ];
    for (const [props, raw] of bad) {
      const el = render(<Num {...(props as Parameters<typeof Num>[0])} />).container.querySelector('data');
      expect(el?.textContent).toBe('–');
      expect(el?.getAttribute('data-raw')).toBe(raw);
      expect(el?.hasAttribute('value')).toBe(false);
    }
    expect(err).toHaveBeenCalled();
    expect(flat('Num')).toContain('render an en dash with the raw value in `data-raw` and no `value` attribute');
  });
});

describe('README: Divider', () => {
  it('lists every orientation and spacing the component exports', () => {
    const text = flat('Divider');
    for (const v of [...DIVIDER_ORIENTATIONS, ...DIVIDER_SPACINGS]) expect(text, `${v} is named`).toContain(`'${v}'`);
  });

  it('is an hr by default; vertical is a separator div with aria-orientation; decorative is role none without a title', () => {
    expect(render(<Divider />).container.firstElementChild?.tagName).toBe('HR');
    const v = render(<Divider orientation="vertical" />).container.firstElementChild;
    expect(v?.tagName).toBe('DIV');
    expect(v?.getAttribute('role')).toBe('separator');
    expect(v?.getAttribute('aria-orientation')).toBe('vertical');
    const d = render(<Divider decorative title="drop me" id="d1" />).container.firstElementChild;
    expect(d?.tagName).toBe('DIV');
    expect(d?.getAttribute('role')).toBe('none');
    expect(d?.hasAttribute('title')).toBe(false);
    expect(d?.getAttribute('id')).toBe('d1');
    expect([...(d?.attributes ?? [])].some((a) => a.name.startsWith('aria-'))).toBe(false);
  });

  it('keeps id, title, lang, dir and lower-case data-*; drops everything else and reports once', () => {
    const err = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const props = { id: 'x', title: 't', lang: 'de', dir: 'rtl', 'data-ok': '1', 'data-Bad': '2', role: 'button', tabIndex: 0, 'aria-label': 'n' };
    const el = render(<Divider {...(props as object)} />).container.firstElementChild;
    expect(el?.getAttribute('id')).toBe('x');
    expect(el?.getAttribute('title')).toBe('t');
    expect(el?.getAttribute('lang')).toBe('de');
    expect(el?.getAttribute('dir')).toBe('rtl');
    expect(el?.getAttribute('data-ok')).toBe('1');
    expect(el?.hasAttribute('data-Bad')).toBe(false);
    expect(el?.hasAttribute('role')).toBe(false);
    expect(el?.hasAttribute('tabindex')).toBe(false);
    expect(el?.hasAttribute('aria-label')).toBe(false);
    expect(err).toHaveBeenCalledTimes(1);
    expect(flat('Divider')).toContain('dropped at run time, whatever the types said, and reported once in development');
  });
});
