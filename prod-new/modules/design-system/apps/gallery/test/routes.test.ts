import { describe, expect, it } from 'vitest';
import { parseRoute, rowId, rowUrl } from '../src/routes.ts';

describe('row addresses', () => {
  it('turns a state text into a slug', () => {
    expect(rowId('default, with every callback a caller can pass')).toBe('default-with-every-callback-a-caller-can-pass');
    expect(rowId('  --No visible label, named by aria-label--  ')).toBe('no-visible-label-named-by-aria-label');
  });

  it('round-trips a row address through the route parser', () => {
    expect(parseRoute(rowUrl('Switch', 'on', 'rtl').slice(1))).toEqual({ kind: 'row', component: 'Switch', id: 'on', dir: 'rtl' });
    expect(parseRoute(rowUrl('Button', 'disabled').slice(1))).toEqual({ kind: 'row', component: 'Button', id: 'disabled', dir: 'ltr' });
  });

  it('lists the index for no parameters and refuses a half address or an unknown direction', () => {
    expect(parseRoute('')).toEqual({ kind: 'index' });
    expect(parseRoute('?c=Switch').kind).toBe('bad');
    expect(parseRoute('?row=on').kind).toBe('bad');
    expect(parseRoute('?c=Switch&row=on&dir=up').kind).toBe('bad');
  });
});
