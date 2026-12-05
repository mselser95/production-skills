// provenance: candidate; ttl: 2027-06-30; subject: every data-* attribute Num.tsx writes in its JSX is in RESERVED_DATA (read from the source), so a caller's attribute of that name is dropped and cannot pose as the component's marker; NUM_OWN_PROPS is read-only
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { render } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import { Num } from '../src/index.ts';
import { NUM_OWN_PROPS, RESERVED_DATA } from '../src/components/Num/Num.tsx';

const source = readFileSync(join(dirname(fileURLToPath(import.meta.url)), '..', 'src/components/Num/Num.tsx'), 'utf8').replace(/\/\*[\s\S]*?\*\//g, '').replace(/^\s*\/\/.*$/gm, ''); // comments stripped, as batch4-components-readme's source()
// JSX attribute writes only: a name followed by `=` and a value, not the names in comments or strings of the reserved list.
const written = [...new Set([...source.matchAll(/[\s>]((?:data)-[a-z0-9_.:-]+)=[{"']/g)].map((m) => m[1]))].sort();

/** Every data-* attribute name on the elements Num renders with no caller props, down both paths. */
function renderedDataNames(value: number): string[] {
  const { container, unmount } = render(<Num value={value} />);
  const names = [...container.querySelectorAll('*')].flatMap((el) => el.getAttributeNames().filter((n) => n.startsWith('data-')));
  unmount();
  return names;
}

describe('Num reserved data attributes', () => {
  it('finds the data-* writes in the JSX (the scan is not vacuous)', () => {
    expect(written).toContain('data-raw');
  });

  it('reserves every data-* attribute Num writes itself, and only those', () => {
    expect([...RESERVED_DATA].sort()).toEqual(written);
  });

  it('reserves exactly the data-* attributes the rendered DOM carries, on the formatting and the fallback path', () => {
    const spy = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const names = [...new Set([...renderedDataNames(1234.5), ...renderedDataNames(Number.NaN)])].sort();
    spy.mockRestore();
    expect(names).toEqual([...RESERVED_DATA].sort());
  });

  it('keeps RESERVED_DATA read-only at the type level', () => {
    const typeOnly = (): void => {
      // @ts-expect-error a readonly array has no push; tsc is RED if the list is a mutable string[] again
      RESERVED_DATA.push('x');
    };
    expect(typeof typeOnly).toBe('function');
  });

  it('keeps NUM_OWN_PROPS read-only: declared as const, so a write is a type error', () => {
    expect(source).toMatch(/export const NUM_OWN_PROPS = \[[^\]]*\] as const;/);
    expect(NUM_OWN_PROPS.length).toBeGreaterThan(0);
    const typeOnly = (): void => {
      // @ts-expect-error a readonly tuple has no push; tsc is RED if the list is a mutable string[] again
      NUM_OWN_PROPS.push('x');
    };
    expect(typeof typeOnly).toBe('function');
  });
});
