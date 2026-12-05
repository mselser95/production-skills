// provenance: candidate; ttl: 2027-06-30; subject: the README sections of Num and Divider state what the code does (each props table's first column is exactly the props type's keys, read from the component source, and the exported value lists and allowlists are the README's; the claims about run-time behaviour are run: Num formats through Intl by format, requires currency and unit with their formats at run time, and renders an en dash with data-raw for what it cannot format; Divider's allowlist, decorative none role without a title, and vertical separator are as stated); the four parts every section has are checked in test/components-readme.test.ts
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { render } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { DIVIDER_ORIENTATIONS, DIVIDER_SPACINGS, Divider, NUM_FORMATS, NUM_NOTATIONS, NUM_SIGN_DISPLAYS, Num } from '../src/index.ts';
import { NUM_OWN_PROPS } from '../src/components/Num/Num.tsx';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');
const readme = readFileSync(join(root, 'README.md'), 'utf8').replace(/```[\s\S]*?```/g, '');

function section(name: string): string {
  const m = new RegExp(`^## ${name}\\n([\\s\\S]*?)(?=^## |$(?![\\s\\S]))`, 'm').exec(readme);
  return m?.[1] ?? '';
}
const flat = (name: string): string => section(name).replace(/\s+/g, ' ');

const SPLIT = /(?<!\\)\|/;
type Row = { first: string; second: string };

/** The README props table of a section: every row after the header, as its first and second cells. */
function rows(name: string): Row[] {
  return section(name)
    .split('\n')
    .filter((line) => line.startsWith('| ') && !/^\|[-| ]+\|$/.test(line))
    .map((line) => ({ first: line.split(SPLIT)[1] ?? '', second: line.split(SPLIT)[2] ?? '' }))
    .filter((r) => r.first.trim() !== 'Prop');
}

/** The prop names the README documents: the identifiers in each first cell, but not the rows that say `not props` (`data-*` is a pattern, not a prop). */
function documentedProps(name: string): string[] {
  return rows(name)
    .filter((r) => r.second.trim() !== 'not props')
    .flatMap((r) => [...r.first.matchAll(/`([A-Za-z]\w*)`/g)].map((m) => m[1] ?? ''))
    .sort();
}

/** The quoted values in the Type cell of one prop's row. */
function documentedValues(name: string, prop: string): string[] {
  const row = rows(name).find((r) => r.first.includes(`\`${prop}\``));
  return [...(row?.second ?? '').matchAll(/'(\w+)'/g)].map((m) => m[1] ?? '').sort();
}

const source = (name: string): string => readFileSync(join(root, 'src', 'components', name, `${name}.tsx`), 'utf8').replace(/\/\*[\s\S]*?\*\//g, '').replace(/^\s*\/\/.*$/gm, '');

/** The attribute allowlist (`const ALLOWED = [...]`) read from the component source. */
function allowlist(name: string): string[] {
  const body = /const ALLOWED = \[([^\]]*)\]/.exec(source(name))?.[1] ?? '';
  return [...body.matchAll(/'([^']+)'/g)].map((m) => m[1] ?? '').sort();
}

/** Every prop a props type declares, read from the component source: its own members, the allowlist and the `Pick` names. */
/** The members of `NumProps = A & B`, read from the source. */
function intersectionMembers(name: string, type: string): string[] {
  const m = new RegExp(`type ${type} =([^;]+);`).exec(source(name));
  if (!m) throw new Error(`type ${type} is not declared in the ${name} source`);
  return (m[1] ?? '').split('&').map((x) => x.trim());
}

function typeProps(name: string, typeNames: string[]): string[] {
  const src = source(name);
  const keys = new Set<string>(allowlist(name));
  for (const t of typeNames) {
    const start = src.indexOf(`type ${t} =`);
    if (start < 0) throw new Error(`type ${t} is not declared in the ${name} source`);
    const rest = src.slice(start);
    const block = rest.slice(0, rest.search(/;\n(?=\S|\n)/) + 1);
    for (const m of block.matchAll(/(?:^|[{;\n])\s*(\w+)\??\s*:/g)) keys.add(m[1] ?? '');
    for (const m of (/Pick<\s*ComponentPropsWithRef<'\w+'>\s*,\s*([^>]*)>/.exec(block)?.[1] ?? '').matchAll(/'(\w+)'/g)) keys.add(m[1] ?? '');
  }
  return [...keys].sort();
}

afterEach(() => {
  vi.restoreAllMocks();
});

describe('README: Num', () => {
  it('the props table names exactly the props the type declares, and nothing it leaves out', () => {
    const declared = typeProps('Num', intersectionMembers('Num', 'NumProps'));
    expect(declared.length, 'no prop was read from the Num types').toBeGreaterThan(8);
    expect(documentedProps('Num')).toEqual(declared);
    expect(rows('Num').some((r) => r.second.trim() === 'not props'), 'the "everything else" row is missing').toBe(true);
  });

  it('NUM_OWN_PROPS is exactly the props the types declare, less the DOM allowlist', () => {
    const declared = typeProps('Num', intersectionMembers('Num', 'NumProps')).filter((k) => !allowlist('Num').includes(k));
    expect([...NUM_OWN_PROPS].sort()).toEqual(declared);
  });

  it('the README lists exactly the exported format, notation and signDisplay values, and the allowlist', () => {
    expect(documentedValues('Num', 'format')).toEqual([...NUM_FORMATS].sort());
    expect(documentedValues('Num', 'notation')).toEqual([...NUM_NOTATIONS].sort());
    expect(documentedValues('Num', 'signDisplay')).toEqual([...NUM_SIGN_DISPLAYS].sort());
    expect(allowlist('Num')).toEqual(['dir', 'id', 'lang', 'title']);
    const row = rows('Num').find((r) => r.first.includes('lower-case `data-*`'));
    expect([...(row?.first ?? '').matchAll(/`([a-z]+)`/g)].map((m) => m[1]).sort()).toEqual(allowlist('Num'));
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
    for (const cause of ['not a finite number or a bigint', 'a missing currency or unit', 'a bad locale', 'an invalid `format`, `signDisplay` or `notation` at run time', 'bad digit options']) expect(flat('Num'), cause).toContain(cause);
    for (const props of [{ value: 5, format: 'bogus' }, { value: 5, signDisplay: 'bogus' }, { value: 5, notation: 'bogus' }, { value: '5' }]) {
      expect(render(<Num {...(props as unknown as Parameters<typeof Num>[0])} />).container.querySelector('data')?.textContent, JSON.stringify(props)).toBe('–');
    }
  });
});

describe('README: Divider', () => {
  it('lists every orientation and spacing the component exports', () => {
    const text = flat('Divider');
    for (const v of [...DIVIDER_ORIENTATIONS, ...DIVIDER_SPACINGS]) expect(text, `${v} is named`).toContain(`'${v}'`);
  });

  it('the props table names exactly the props the type declares; orientation and spacing values and the allowlist match the exports', () => {
    const declared = typeProps('Divider', ['DividerProps']);
    expect(declared.length, 'no prop was read from the Divider type').toBeGreaterThan(6);
    expect(documentedProps('Divider')).toEqual(declared);
    expect(declared).toContain('decorative');
    expect(documentedValues('Divider', 'orientation')).toEqual([...DIVIDER_ORIENTATIONS].sort());
    expect(documentedValues('Divider', 'spacing')).toEqual([...DIVIDER_SPACINGS].sort());
    expect(allowlist('Divider')).toEqual(['dir', 'id', 'lang', 'title']);
    const row = rows('Divider').find((r) => r.first.includes('lower-case `data-*`'));
    expect([...(row?.first ?? '').matchAll(/`([a-z]+)`/g)].map((m) => m[1]).sort()).toEqual(allowlist('Divider'));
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
