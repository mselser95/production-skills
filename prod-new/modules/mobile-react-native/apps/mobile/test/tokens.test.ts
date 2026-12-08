// provenance: candidate; ttl: 2027-06-30; subject: the app's theme is the design system's own token file, converted for React Native, and every path the app reads exists in it
import { readFileSync } from 'node:fs';
import raw from '@ds-scope/tokens/json';
import { THEMES, buildTheme, toColor, toLength, toNumber, touchSlop } from '../src/ui/tokens.ts';
import type { TokenSource } from '../src/ui/tokens.ts';

const DIST = require.resolve('@ds-scope/tokens/json');
const REAL = JSON.parse(readFileSync(DIST, 'utf8')) as TokenSource;

describe('tokens', () => {
  it('the module reads the token file the design system builds (not a copy)', () => {
    expect(raw).toEqual(REAL);
  });

  it('converts rem at the CSS root size and px as they are', () => {
    expect(toLength('1rem')).toBe(16);
    expect(toLength('0.25rem')).toBe(4);
    expect(toLength('2px')).toBe(2);
    expect(toLength('0rem')).toBe(0);
  });

  it.each(['', '1em', '10', 'auto', '12pt', 'NaNrem'])('refuses %p as a length', (v) => {
    expect(() => toLength(v)).toThrow(/not a length/);
  });

  it.each(['red', '#12', '#12345', 'rgb(0,0,0)', '#gggggg', ''])('refuses %p as a colour', (v) => {
    expect(() => toColor(v)).toThrow(/not a hex colour/);
  });

  it('accepts 6 and 8 digit hex colours', () => {
    expect(toColor('#1b2028')).toBe('#1b2028');
    expect(toColor('#0000001a')).toBe('#0000001a');
  });

  it('numbers: a finite number only', () => {
    expect(toNumber('1.35')).toBe(1.35);
    expect(() => toNumber('')).toThrow();
    expect(() => toNumber('x')).toThrow();
  });

  it('light and dark both build, with the semantic colours of their own table', () => {
    expect(THEMES.light.color.text.primary).toBe(REAL.themes.light['color.text.primary']);
    expect(THEMES.dark.color.text.primary).toBe(REAL.themes.dark['color.text.primary']);
    expect(THEMES.light.color.text.primary).not.toBe(THEMES.dark.color.text.primary);
  });

  it('lengths match the CSS the web apps load (same source): control heights, radius, spacing', () => {
    expect(THEMES.light.controlHeight).toEqual({ sm: 32, md: 40, lg: 48, xl: 56 });
    expect(THEMES.light.radius.md).toBe(8);
    expect(THEMES.light.space.inset.md).toBe(16);
    expect(THEMES.light.borderWidth.thin).toBe(1);
  });

  it('a missing token fails at build time with its path, not at paint time', () => {
    const shared = Object.fromEntries(Object.entries(REAL.shared).filter(([k]) => k !== 'controlHeight.md'));
    expect(() => buildTheme('light', { ...REAL, shared })).toThrow('design token missing: controlHeight.md');
  });

  it('a malformed token fails with its value', () => {
    expect(() => buildTheme('light', { ...REAL, shared: { ...REAL.shared, 'radius.md': 'round' } })).toThrow('design token is not a length: round');
    expect(() => buildTheme('dark', { ...REAL, themes: { ...REAL.themes, dark: { ...REAL.themes.dark, 'color.text.primary': 'white' } } })).toThrow('not a hex colour');
  });

  it('touch slop fills a short control up to the large one, and is zero for large and above', () => {
    expect(touchSlop(THEMES.light, 'sm')).toEqual({ top: 8, bottom: 8 });
    expect(touchSlop(THEMES.light, 'lg')).toEqual({ top: 0, bottom: 0 });
    expect(touchSlop(THEMES.light, 'xl')).toEqual({ top: 0, bottom: 0 });
  });
});
